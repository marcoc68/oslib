//+------------------------------------------------------------------+
//|                                             osc_saldo_diario.mqh |
//+------------------------------------------------------------------+
#ifndef OSC_SALDO_DIARIO_MQH
#define OSC_SALDO_DIARIO_MQH

#include <Generic/HashMap.mqh>

struct osc_deal_saldo_diario
{
   ulong ticket;
   int quantidadeDeals;
   double quantidadeContratos;
   double tarifas;
   double pedagio;
   double saldoLiquido;
   double resultadoEa;
};

enum osc_estado_saldo_diario
{
   OSC_SALDO_DIARIO_INDISPONIVEL = -1,
   OSC_SALDO_DIARIO_INDEFINIDO = 0,
   OSC_SALDO_DIARIO_DISPONIVEL = 1,
   OSC_SALDO_DIARIO_INCOMPLETO = 2
};

class osc_saldo_diario
{
private:
   string m_simbolo;
   long m_magic;
   double m_tarifa;
   double m_pedagio;
   int m_quantidadeDeals;
   double m_quantidadeContratos;
   double m_tarifas;
   double m_pedagios;
   double m_saldoLiquido;
   double m_resultadoEa;
   osc_deal_saldo_diario m_deals[];
   CHashMap<ulong,int> m_indicePorTicket;
   datetime m_inicioDia;
   int m_estado;
   string m_aviso;

   datetime InicioDoDia(datetime horario)
   {
      return StringToTime(TimeToString(horario, TIME_DATE));
   }

   void Invalidar(string motivo)
   {
      if(m_estado != OSC_SALDO_DIARIO_INDISPONIVEL)
         Print("Resumo diário indisponível: ", motivo);
      m_estado = OSC_SALDO_DIARIO_INDISPONIVEL;
   }

   int IndiceDeal(ulong ticket)
   {
      int indice = -1;
      if(m_indicePorTicket.TryGetValue(ticket, indice))
         return indice;
      return -1;
   }

   void SubtrairDeal(int indice)
   {
      m_quantidadeDeals -= m_deals[indice].quantidadeDeals;
      m_quantidadeContratos -= m_deals[indice].quantidadeContratos;
      m_tarifas -= m_deals[indice].tarifas;
      m_pedagios -= m_deals[indice].pedagio;
      m_saldoLiquido -= m_deals[indice].saldoLiquido;
      m_resultadoEa -= m_deals[indice].resultadoEa;
   }

   void CalcularContribuicao(ulong ticket, osc_deal_saldo_diario &deal)
   {
      long tipo = HistoryDealGetInteger(ticket, DEAL_TYPE);
      long magic = HistoryDealGetInteger(ticket, DEAL_MAGIC);
      string simbolo = HistoryDealGetString(ticket, DEAL_SYMBOL);
      double volume = HistoryDealGetDouble(ticket, DEAL_VOLUME);
      double lucro = HistoryDealGetDouble(ticket, DEAL_PROFIT);
      double comissao = HistoryDealGetDouble(ticket, DEAL_COMMISSION);
      double swap = HistoryDealGetDouble(ticket, DEAL_SWAP);
      double tarifaServidor = HistoryDealGetDouble(ticket, DEAL_FEE);

      deal.ticket = ticket;
      deal.quantidadeDeals = (tipo == DEAL_TYPE_BUY || tipo == DEAL_TYPE_SELL) ? 1 : 0;
      deal.quantidadeContratos = deal.quantidadeDeals > 0 ? volume / 2.0 : 0;
      deal.tarifas = 0;
      deal.pedagio = deal.quantidadeDeals > 0 && magic == m_magic
                     ? m_pedagio * volume / 2.0
                     : 0;
      if(deal.quantidadeDeals > 0)
         deal.tarifas = TarifaAdicionalDeal(tipo, volume) - (comissao + tarifaServidor);
      deal.saldoLiquido = deal.quantidadeDeals > 0 ? lucro + swap - deal.tarifas : 0;
      deal.resultadoEa = 0;
      if(simbolo == m_simbolo && magic == m_magic)
         deal.resultadoEa = deal.quantidadeDeals > 0
                            ? deal.saldoLiquido
                            : lucro + comissao + swap + tarifaServidor;
   }

   bool AcrescentarDeal(osc_deal_saldo_diario &deal)
   {
      int quantidade = ArraySize(m_deals);
      if(ArrayResize(m_deals, quantidade + 1) < 0)
      {
         Invalidar("não foi possível ampliar o cache de deals");
         return false;
      }

      m_deals[quantidade] = deal;
      if(!m_indicePorTicket.Add(deal.ticket, quantidade))
      {
         ArrayResize(m_deals, quantidade);
         Invalidar("não foi possível indexar o ticket do deal");
         return false;
      }
      m_quantidadeDeals += deal.quantidadeDeals;
      m_quantidadeContratos += deal.quantidadeContratos;
      m_tarifas += deal.tarifas;
      m_pedagios += deal.pedagio;
      m_saldoLiquido += deal.saldoLiquido;
      m_resultadoEa += deal.resultadoEa;
      return true;
   }

   bool AcumularDealInicial(ulong ticket)
   {
      datetime horario = (datetime)HistoryDealGetInteger(ticket, DEAL_TIME);
      if(InicioDoDia(horario) != m_inicioDia)
         return true;
      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != m_simbolo)
         return true;

      osc_deal_saldo_diario deal;
      CalcularContribuicao(ticket, deal);
      return AcrescentarDeal(deal);
   }

public:
   void Configurar(string simbolo, long magic, double tarifa, double pedagio = 0.0)
   {
      m_simbolo = simbolo;
      m_magic = magic;
      m_tarifa = tarifa;
      m_pedagio = pedagio;
   }

   double TarifaAdicionalDeal(long tipo, double volume)
   {
      if(tipo != DEAL_TYPE_BUY && tipo != DEAL_TYPE_SELL)
         return 0;
      return m_tarifa * volume / 2.0;
   }

   bool CarregarInicial()
   {
      datetime agora = TimeCurrent();
      m_inicioDia = InicioDoDia(agora);
      m_quantidadeDeals = 0;
      m_quantidadeContratos = 0;
      m_tarifas = 0;
      m_pedagios = 0;
      m_saldoLiquido = 0;
      m_resultadoEa = 0;
      m_aviso = "";
      ArrayResize(m_deals, 0);
      m_indicePorTicket.Clear();
      m_estado = OSC_SALDO_DIARIO_INDEFINIDO;

      if(!HistorySelect(m_inicioDia, agora))
      {
         Invalidar("falha ao carregar o histórico na inicialização");
         return false;
      }

      int quantidade = HistoryDealsTotal();
      for(int i = 0; i < quantidade; i++)
      {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0 || !AcumularDealInicial(ticket))
         {
            Invalidar("falha ao acumular o histórico inicial");
            return false;
         }
      }

      m_estado = OSC_SALDO_DIARIO_DISPONIVEL;
      return true;
   }

   void AtualizarDia()
   {
      datetime inicioDiaAtual = InicioDoDia(TimeCurrent());
      if(inicioDiaAtual == m_inicioDia)
         return;

      if(ArrayResize(m_deals, 0) < 0)
         Invalidar("não foi possível zerar o cache na virada do dia");
      m_indicePorTicket.Clear();
      m_quantidadeDeals = 0;
      m_quantidadeContratos = 0;
      m_tarifas = 0;
      m_pedagios = 0;
      m_saldoLiquido = 0;
      m_resultadoEa = 0;
      m_inicioDia = inicioDiaAtual;
      if(m_estado == OSC_SALDO_DIARIO_INCOMPLETO)
      {
         m_estado = OSC_SALDO_DIARIO_DISPONIVEL;
         m_aviso = "";
      }
   }

   bool AtualizarDealSelecionado(ulong ticket)
   {
      RemoverDeal(ticket);
      if(m_estado == OSC_SALDO_DIARIO_INDISPONIVEL)
         return false;

      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != m_simbolo)
         return true;

      datetime horario = (datetime)HistoryDealGetInteger(ticket, DEAL_TIME);
      if(InicioDoDia(horario) != m_inicioDia)
         return true;

      osc_deal_saldo_diario deal;
      CalcularContribuicao(ticket, deal);
      return AcrescentarDeal(deal);
   }

   void RemoverDeal(ulong ticket)
   {
      int indice = IndiceDeal(ticket);
      if(indice < 0)
         return;

      SubtrairDeal(indice);
      int quantidade = ArraySize(m_deals);
      int ultimo = quantidade - 1;
      ulong ticketRemovido = m_deals[indice].ticket;
      if(indice != ultimo)
      {
         m_deals[indice] = m_deals[ultimo];
         if(!m_indicePorTicket.TrySetValue(m_deals[indice].ticket, indice))
            Invalidar("não foi possível atualizar o índice do cache de deals");
      }
      m_indicePorTicket.Remove(ticketRemovido);
      if(ArrayResize(m_deals, quantidade - 1) < 0)
         Invalidar("não foi possível ajustar o cache de deals");
   }

   void RegistrarFalhaConsulta(ulong ticket, int erro)
   {
      m_estado = OSC_SALDO_DIARIO_INCOMPLETO;
      m_aviso = "Resumo incompleto: falha ao consultar o deal "
                + IntegerToString((long)ticket)
                + " (erro " + IntegerToString(erro) + ")";
      Print(m_aviso);
   }

   int Estado()
   {
      return (int)m_estado;
   }

   bool resumoIndisponivel()
   {
      return m_estado == OSC_SALDO_DIARIO_INDISPONIVEL;
   }

   bool resumoIncompleto()
   {
      return m_estado == OSC_SALDO_DIARIO_INCOMPLETO;
   }

   int QuantidadeDeals()
   {
      return m_quantidadeDeals;
   }

   double quantidadeContratos()
   {
      return m_quantidadeContratos;
   }

   double Tarifas()
   {
      return m_tarifas;
   }

   double Pedagios()
   {
      return m_pedagios;
   }

   double SaldoLiquido()
   {
      return m_saldoLiquido;
   }

   double ResultadoEa()
   {
      return m_resultadoEa;
   }

   string Aviso()
   {
      return m_aviso;
   }
};

#endif