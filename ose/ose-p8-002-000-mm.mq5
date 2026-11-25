//+------------------------------------------------------------------+
//| MM_Basico.mq5                                                    |
//| Market maker passivo (versão didática) para WIN / WDO na B3      |
//|                                                                  |
//| Requisitos:                                                      |
//|  - Conta NETTING (padrão da B3)                                  |
//|  - Rodar no gráfico do contrato vigente (ex.: WINZ26)            |
//|  - Testar em CONTA DEMO: o book não funciona no Strategy Tester  |
//|                                                                  |
//| Valores iniciais sugeridos (ajuste com seus dados):              |
//|                WIN   WDO   MES   MNQ                                     |
//| CustoRT        2.5   0.25  0.08  0.20  (ptos, ida e volta, sem corretag) |
//| Margem         1.0   0.25  0.05  0.05                                    |
//| Beta           2.0   0.5   0.10  0.10                                    |
//| K              0.5   0.1   0.05  0.05                                    |
//| DecaiFluxo     0.95  0.95  0.99  0.99 Mais negócios, mais memória        |
//| DecaiVolat     0.98  0,98  0,99  0,99 Mais negócios, mais memória        |
//| SpreadMaxTicks 4     4     3     3                                       |
//+------------------------------------------------------------------+
#property copyright "Market Maker preco justo"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>
#include <oslib/osc/Log.mqh>
#include <oslib/osc/data/osc_db_mm.mqh>
#include <oslib/osc/osc_saldo_diario.mqh>

//--- Operação
CTrade trade;
osc_db_mm g_db;
input group "Operação"
input double InpLote           = 1;        // Lote por ordem (contratos)
input double InpPosMax         = 1;        // Posição máxima comprada ou vendida
input long   InpMagic          = 20261026; // Número mágico (identifica as ordens do robô)

//--- Preço justo
input group "Preço justo"
input int    InpTicksBook      = 10;       // Profundidade do book lida (em ticks a partir do topo)
input double InpLambda         = 0.5;      // Lambda:Quão rápido o peso cai nos níveis distantes
input double InpAlpha          = 1.0;      // Alpha:Confiança no desequilíbrio do book (1 = padrão)
input double InpBeta           = 2.0;      // Beta:Pontos somados por unidade de fluxo
input double InpDecaiFluxo     = 0.95;     // DecaiFluxo: Memória do fluxo (0.95 = lembra ~20 negócios)
input double InpK              = 0.5;      // K:Pontos de deslocamento por contrato de posição

//--- Cotação
input group "Cotação"
input double InpCustoRT        = 2.4;      // CustoRT: Custo ida e volta em pontos (taxas + corretagem) (win=0,5 e wdo = 2.5)
input double TARIFA            = 2.4;      // TARIFA: Custo adicional por contrato (ida e volta), na moeda da conta
input double InpMargem         = 1.0;      // Margem: Lucro mínimo desejado em pontos
input double InpFatorVolat     = 1.0;      // FatorVolat:Quanto afastar as cotações quando o mercado agita
input double InpDecaiVolat     = 0.98;     // DecaiVolat:Memória da volatilidade
input int    InpReajusteTicks  = 1;        // ReajusteTicks:Só mexe na ordem se o preço mudar este nº de ticks
input int    InpIntervaloMs    = 200;      // IntervaloMs:Intervalo mínimo entre recálculos (ms)
input int    InpSpreadMaxTicks = 3;        // SpreadMaxTicks:Se o spread passar disso, não cota
input double InpTamanhoTick    = 1;        // TamanhoTick:Multiplica o tamnho do tick original

//--- Saída
input group "Saída"
input int    InpTakeProfitTicks = 0;      // Limite do take profit em ticks de trabalho; 0 desativa

//--- Horário e risco
input group "Horário e risco"
input string InpInicio         = "00:00";  // Começa a cotar (horário do servidor)
input string InpFim            = "24:00";  // Para de cotar e zera a posição
input double InpPerdaDiaria    = 300.0;    // Perda máxima no dia (R$). Atingiu: para tudo

//--- Estado interno
double g_tick       = 0;     // tamanho do tick do ativo
double g_ewmaSinal  = 0;     // soma ponderada de (sinal x volume) dos negócios
double g_ewmaVol    = 0;     // soma ponderada do volume dos negócios
double g_volat      = 0;     // volatilidade recente do preço (em pontos)
double g_midAnt     = 0;     // meio do book na leitura anterior
uint   g_ultimo     = 0;     // instante do último recálculo
bool   g_parado     = false; // true = stop diário acionado
int    g_diaParado  = -1;    // dia do ano em que o stop foi acionado
int    g_minIni     = 0;     // início em minutos desde 00:00
int    g_minFim     = 0;     // fim em minutos desde 00:00
long   g_ultimoTickMsc = -1; // time_msc do último tick consumido
int    g_ticksNoUltimoMsc = 0; // ticks já consumidos nesse milissegundo
uint   g_ultimaAtualizacaoPainel = 0;

#define LOTE_TICKS 2000
#define MAX_TICKS 65536

struct DadosCotacao
{
   double melhorBid;
   double melhorAsk;
   double qb;
   double qa;
   double desequilibrio;
   double mid;
   double micro;
   double fluxo;
   double justo;
   double posicao;
   double reserva;
   double delta;
   double precoBid;
   double precoAsk;
};

osc_saldo_diario g_saldoDiario;

//+------------------------------------------------------------------+
int MinutosHM(string s)
{
   return (int)StringToInteger(StringSubstr(s, 0, 2)) * 60
        + (int)StringToInteger(StringSubstr(s, 3, 2));
}

//+------------------------------------------------------------------+
int ValidarParametrosInicializacao()
{
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) != ACCOUNT_TRADE_MODE_DEMO) {
      Print("Este EA foi configurado para coletar dados somente em conta demo");
      return INIT_FAILED;
   }

   ENUM_ACCOUNT_MARGIN_MODE modoMargem = (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(modoMargem != ACCOUNT_MARGIN_MODE_RETAIL_NETTING
      && modoMargem != ACCOUNT_MARGIN_MODE_EXCHANGE) {
      Print("Este EA requer uma conta netting ou exchange; contas hedging não são suportadas");
      return INIT_FAILED;
   }

   if(InpIntervaloMs <= 0) {
      Print("Intervalo de recálculo deve ser positivo");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpTakeProfitTicks < 0) {
      Print("Take profit em ticks de trabalho não pode ser negativo");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(TARIFA < 0) {
      Print("TARIFA não pode ser negativa");
      return INIT_PARAMETERS_INCORRECT;
   }

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
bool InicializarMercado() {
   g_tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE)*InpTamanhoTick;
   if(g_tick <= 0) {
      Print("Tick inválido para ", _Symbol);
      return false;
   }
   if(!MarketBookAdd(_Symbol)) {
      Print("Falha ao abrir o book de ofertas de ", _Symbol);
      return false;
   }
   if(!EventSetMillisecondTimer(InpIntervaloMs)) {
      Print("Falha ao iniciar o temporizador de ", InpIntervaloMs, " ms");
      MarketBookRelease(_Symbol);
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
bool AbrirSessaoColeta() {
   string dbname = "ose_mm_" + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN))
                   + "_" + _Symbol + ".sqlite";
   return g_db.OpenSession(dbname,
                           _Symbol,
                           AccountInfoString(ACCOUNT_SERVER),
                           (long)AccountInfoInteger(ACCOUNT_LOGIN),
                           EnumToString((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)),
                           InpMagic,
                           InpLote,
                           InpPosMax,
                           InpTicksBook,
                           InpLambda,
                           InpAlpha,
                           InpBeta,
                           InpDecaiFluxo,
                           InpK,
                           InpCustoRT,
                           InpMargem,
                           InpFatorVolat,
                           InpDecaiVolat,
                           InpReajusteTicks,
                           InpIntervaloMs,
                           InpSpreadMaxTicks,
                           InpTakeProfitTicks,
                           InpInicio,
                           InpFim,
                           InpPerdaDiaria);
}

//+------------------------------------------------------------------+
int OnInit() {
   int resultadoValidacao = ValidarParametrosInicializacao();
   if(resultadoValidacao != INIT_SUCCEEDED)
      return resultadoValidacao;

   if(!InicializarMercado())
      return INIT_FAILED;

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFilling(ORDER_FILLING_RETURN); // padrão para ordens limite na B3
   g_minIni = MinutosHM(InpInicio);
   g_minFim = MinutosHM(InpFim);
   g_saldoDiario.Configurar(_Symbol, InpMagic, TARIFA);
   g_saldoDiario.CarregarInicial();
   if(!AbrirSessaoColeta()) {
      EventKillTimer();
      MarketBookRelease(_Symbol);
      return INIT_FAILED;
   }
   AtualizarPainelConta();
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason) {
   EventKillTimer();
   Comment("");
   if(g_db.SessionOpen()) {
      CancelarTodas();
      MarketBookRelease(_Symbol);
      g_db.CloseSession(reason);
   }
}

//+------------------------------------------------------------------+
//| Estabelece a posição inicial sem processar negócios anteriores   |
//+------------------------------------------------------------------+
bool InicializarCursorTicks() {
   MqlTick ultimo[];
   int copiados = CopyTicks(_Symbol, ultimo, COPY_TICKS_ALL, 0, 1);
   if(copiados < 0)
      return false;
   if(copiados == 0) {
      g_ultimoTickMsc = 0;
      g_ticksNoUltimoMsc = 0;
      return true;
   }

   long marco = ultimo[copiados - 1].time_msc;
   uint capacidade = LOTE_TICKS;
   while(true) {
      MqlTick ticks[];
      copiados = CopyTicks(_Symbol, ticks, COPY_TICKS_TRADE, (ulong)marco, capacidade);
      if(copiados < 0)
         return false;

      int noMarco = 0;
      while(noMarco < copiados && ticks[noMarco].time_msc == marco)
         noMarco++;

      if((uint)copiados < capacidade || noMarco < copiados) {
         g_ultimoTickMsc = marco;
         g_ticksNoUltimoMsc = noMarco;
         return true;
      }

      if(capacidade >= MAX_TICKS) return false;
      capacidade = (uint)MathMin((double)capacidade * 2.0, (double)MAX_TICKS);
   }
}

//+------------------------------------------------------------------+
void ProcessarLoteTicks(MqlTick &ticks[],
                        int copiados,
                        long &ultimoMsc,
                        int &quantidadeUltimoMsc,
                        int &ignorados,
                        double &ewmaSinal,
                        double &ewmaVol)
{
   for(int i = 0; i < copiados; i++) {
      if(ticks[i].time_msc < ultimoMsc)
         continue;
      if(ticks[i].time_msc == ultimoMsc && ignorados < quantidadeUltimoMsc) {
         ignorados++;
         continue;
      }
      if(ticks[i].time_msc > ultimoMsc) {
         ultimoMsc = ticks[i].time_msc;
         quantidadeUltimoMsc = 0;
      }
      if(ticks[i].time_msc == ultimoMsc) quantidadeUltimoMsc++;

      double sinal = 0;
      if((ticks[i].flags & TICK_FLAG_BUY)  != 0) sinal =  1.0;
      if((ticks[i].flags & TICK_FLAG_SELL) != 0) sinal = -1.0;
      if(sinal != 0 && ticks[i].volume > 0) {
         ewmaSinal = InpDecaiFluxo * ewmaSinal + sinal * (double)ticks[i].volume;
         ewmaVol   = InpDecaiFluxo * ewmaVol   +         (double)ticks[i].volume;
      }
   }
}

//+------------------------------------------------------------------+
//| Incorpora cada negócio uma única vez ao fluxo                    |
//+------------------------------------------------------------------+
bool AtualizarFluxoTicks(){
   if(g_ultimoTickMsc < 0 && !InicializarCursorTicks()) return false;

   long ultimoMsc = g_ultimoTickMsc;
   int quantidadeUltimoMsc = g_ticksNoUltimoMsc;
   double ewmaSinal = g_ewmaSinal;
   double ewmaVol = g_ewmaVol;
   uint capacidade = LOTE_TICKS;

   while(true) {
      long mscAntes = ultimoMsc;
      int quantidadeAntes = quantidadeUltimoMsc;
      MqlTick ticks[];
      int copiados = CopyTicks(_Symbol, ticks, COPY_TICKS_TRADE, (ulong)ultimoMsc, capacidade);
      if(copiados < 0)
         return false;
      if(copiados == 0)
         break;

      int ignorados = 0;
      ProcessarLoteTicks(ticks,
                         copiados,
                         ultimoMsc,
                         quantidadeUltimoMsc,
                         ignorados,
                         ewmaSinal,
                         ewmaVol);

      if((uint)copiados < capacidade) break;
      if(ultimoMsc == mscAntes && quantidadeUltimoMsc == quantidadeAntes){
         if(capacidade >= MAX_TICKS)
            return false;
         capacidade = (uint)MathMin((double)capacidade * 2.0, (double)MAX_TICKS);
      }
   }

   g_ultimoTickMsc = ultimoMsc;
   g_ticksNoUltimoMsc = quantidadeUltimoMsc;
   g_ewmaSinal = ewmaSinal;
   g_ewmaVol = ewmaVol;
   return true;
}

//+------------------------------------------------------------------+
void ProcessarEvento() {
   if(!AtualizarFluxoTicks()) {
      CancelarTodas();
      AplicarRisco();
      return;
   }
   Recalcular();
}

//+------------------------------------------------------------------+
void AtualizarDiaResumo() {
   g_saldoDiario.AtualizarDia();
}

//+------------------------------------------------------------------+
string formatarQuantidadeContratos(double quantidade)
{
   string texto = DoubleToString(quantidade, 8);
   int separadorDecimal = StringFind(texto, ".");
   if(separadorDecimal >= 0)
   {
      while(StringLen(texto) > separadorDecimal + 1 &&
            StringSubstr(texto, StringLen(texto) - 1, 1) == "0")
         texto = StringSubstr(texto, 0, StringLen(texto) - 1);
      if(StringSubstr(texto, StringLen(texto) - 1, 1) == ".")
         texto = StringSubstr(texto, 0, StringLen(texto) - 1);
   }
   return texto;
}

//+------------------------------------------------------------------+
void AtualizarPainelConta()
{
   uint agoraMs = GetTickCount();
   if(g_ultimaAtualizacaoPainel > 0 && agoraMs - g_ultimaAtualizacaoPainel < 1000)
      return;
   g_ultimaAtualizacaoPainel = agoraMs;

   AtualizarDiaResumo();

   string moeda = AccountInfoString(ACCOUNT_CURRENCY);
   string painel = "Conta: "
                 + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN))
                 + " - " + AccountInfoString(ACCOUNT_SERVER)
                 + "\nSímbolo: " + _Symbol
                 + "\nTarifas do dia: ";
   if(g_saldoDiario.resumoIndisponivel()) {
      painel += "indisponível\nQtd contratos no dia: indisponível"
              + "\nSaldo líquido das transações do dia: indisponível";
   }
   else
   {
      painel += DoubleToString(g_saldoDiario.Tarifas(), 2) + " " + moeda
              + "\nQtd contratos no dia: " + formatarQuantidadeContratos(g_saldoDiario.quantidadeContratos())
              + "\nSaldo líquido das transações do dia: "
              + DoubleToString(g_saldoDiario.SaldoLiquido(), 2) + " " + moeda;
   }
   if(g_saldoDiario.Aviso() != "")
      painel += "\n" + g_saldoDiario.Aviso();

   painel += "\nMargem disponível: "
           + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2) + " " + moeda
           + "\nMargem total (utilizada): "
           + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN), 2) + " " + moeda;
   Comment(painel);
}

//+------------------------------------------------------------------+
void OnTimer()
{
   AtualizarPainelConta();
   ProcessarEvento();
}

//+------------------------------------------------------------------+
//| Cada mudança no book                                             |
//+------------------------------------------------------------------+
void OnBookEvent(const string &simbolo)
{
   if(simbolo == _Symbol)
      ProcessarEvento();
}

//+------------------------------------------------------------------+
//| Registra execuções que alteram a posição líquida do símbolo      |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction& trans,
                        const MqlTradeRequest& request,
                        const MqlTradeResult& result){
   AtualizarDiaResumo();
   if(trans.deal == 0) return;
   if(g_saldoDiario.resumoIndisponivel()) return;

   if(trans.type == TRADE_TRANSACTION_DEAL_DELETE){
      g_saldoDiario.RemoverDeal(trans.deal);
      return;
   }

   if(trans.type != TRADE_TRANSACTION_DEAL_ADD &&
      trans.type != TRADE_TRANSACTION_DEAL_UPDATE) return;

   ResetLastError();
   if(!HistoryDealSelect(trans.deal)) {
      int erro = GetLastError();
      g_saldoDiario.RegistrarFalhaConsulta(trans.deal, erro);
      g_ultimaAtualizacaoPainel = 0;
      AtualizarPainelConta();
      return;
   }
   if(!g_saldoDiario.AtualizarDealSelecionado(trans.deal)) return;

   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) RegistrarDeal(trans.deal);
}

//+------------------------------------------------------------------+
void RegistrarDeal(ulong deal){
   string symbol = HistoryDealGetString(deal, DEAL_SYMBOL);
   if(symbol != _Symbol)
      return;

   long dealMagic = HistoryDealGetInteger(deal, DEAL_MAGIC);
   long dealType = HistoryDealGetInteger(deal, DEAL_TYPE);
   double volume = HistoryDealGetDouble(deal, DEAL_VOLUME);
   double fee = HistoryDealGetDouble(deal, DEAL_FEE)
                - g_saldoDiario.TarifaAdicionalDeal(dealType, volume);
   g_db.InsertDeal(GetTickCount64(),
                   HistoryDealGetInteger(deal, DEAL_TIME_MSC),
                   deal,
                   (ulong)HistoryDealGetInteger(deal, DEAL_ORDER),
                   (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID),
                   symbol,
                   dealMagic,
                   dealType,
                   HistoryDealGetInteger(deal, DEAL_ENTRY),
                   HistoryDealGetInteger(deal, DEAL_REASON),
                   volume,
                   HistoryDealGetDouble(deal, DEAL_PRICE),
                   HistoryDealGetDouble(deal, DEAL_PROFIT),
                   HistoryDealGetDouble(deal, DEAL_COMMISSION),
                   HistoryDealGetDouble(deal, DEAL_SWAP),
                   fee,
                   dealMagic == InpMagic ? 1 : 0);
}

//+------------------------------------------------------------------+
double ResultadoDia(){
   double resultado = g_saldoDiario.ResultadoEa();
   if(PositionSelect(_Symbol))
      resultado += PositionGetDouble(POSITION_PROFIT) + InpCustoRT;
   return resultado;
}

//+------------------------------------------------------------------+
//| Arredondamento ao tick                                           |
//+------------------------------------------------------------------+
double ParaBaixo(double p) { return MathFloor(p / g_tick + 1e-9) * g_tick; }
double ParaCima(double p)  { return MathCeil (p / g_tick - 1e-9) * g_tick; }

//+------------------------------------------------------------------+
//| Posição líquida: positivo = comprado, negativo = vendido         |
//+------------------------------------------------------------------+
double PosLiquida() {
   if(!PositionSelect(_Symbol))
      return 0;
   double v = PositionGetDouble(POSITION_VOLUME);
   return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? v : -v;
}

//+------------------------------------------------------------------+
void CancelarTodas(){
   for(int i = OrdersTotal() - 1; i >= 0; i--)   {
      ulong tk = OrderGetTicket(i);
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      trade.OrderDelete(tk);
   }
}

//+------------------------------------------------------------------+
bool retcodeTradeAceito(bool resultado,
                        string operacao,
                        ulong ticket=0,
                        uint retcodeEsperado=TRADE_RETCODE_DONE){
   uint retcode = trade.ResultRetcode();
   if(resultado && (retcode == TRADE_RETCODE_DONE
                    || retcode == TRADE_RETCODE_NO_CHANGES
                    || retcode == retcodeEsperado))
      return true;

   Print("Operação não confirmada ao ", operacao,
         ticket > 0 ? " ordem " + IntegerToString((long)ticket) : "",
         ". Retcode ", retcode, ": ",
         trade.ResultRetcodeDescription());
   return false;
}

//+------------------------------------------------------------------+
void ZerarPosicao(){
   if(PositionSelect(_Symbol))  trade.PositionClose(_Symbol);
}

//+------------------------------------------------------------------+
//| Aplica os limites de horário e de perda                           |
//+------------------------------------------------------------------+
bool AplicarRisco(){
   AtualizarDiaResumo();
   MqlDateTime d;
   TimeToStruct(TimeCurrent(), d);
   int minutos = d.hour * 60 + d.min;

   if(g_parado && d.day_of_year != g_diaParado)
      g_parado = false;

   if(minutos >= g_minFim) {
      CancelarTodas();
      ZerarPosicao();
      return false;
   }
   if(minutos < g_minIni || g_parado) {
      CancelarTodas();
      return false;
   }

   if(g_saldoDiario.resumoIndisponivel()) {
      CancelarTodas();
      return false;
   }

   if(ResultadoDia() <= -InpPerdaDiaria) {
      g_parado    = true;
      g_diaParado = d.day_of_year;
      CancelarTodas();
      ZerarPosicao();
      Print("Stop diário acionado. Robô parado até amanhã.");
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Mantém UMA ordem limite do tipo pedido no preço desejado.        |
//| preco <= 0 significa "não quero ordem deste lado".               |
//+------------------------------------------------------------------+
void AtualizarOrdem(ENUM_ORDER_TYPE tipo, double preco, double posicao){
   ulong  ticket     = 0;
   double precoAtual = 0;
   double volumePendente = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--) {
      ulong tk = OrderGetTicket(i);
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if((ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE) != tipo) continue;

      double volumeOrdem = OrderGetDouble(ORDER_VOLUME_CURRENT);
      if(ticket == 0) {
         ticket          = tk;
         precoAtual      = OrderGetDouble(ORDER_PRICE_OPEN);
         volumePendente += volumeOrdem;
      } else if(!retcodeTradeAceito(trade.OrderDelete(tk), "cancelar ordem duplicada", tk)) {
         volumePendente += volumeOrdem;
      }
   }

   if(preco <= 0) {
      if(ticket > 0)
         retcodeTradeAceito(trade.OrderDelete(ticket), "cancelar cotação", ticket);
      return;
   }

   preco = NormalizeDouble(preco, _Digits);

   if(ticket == 0) {
      double exposicaoProjetada = tipo == ORDER_TYPE_BUY_LIMIT
                                  ? posicao + InpLote
                                  : posicao - InpLote;
      if(tipo == ORDER_TYPE_BUY_LIMIT && exposicaoProjetada > InpPosMax + 1e-9)
         return;
      if(tipo == ORDER_TYPE_SELL_LIMIT && exposicaoProjetada < -InpPosMax - 1e-9)
         return;

      if(tipo == ORDER_TYPE_BUY_LIMIT)
         retcodeTradeAceito(trade.BuyLimit(InpLote, preco, _Symbol, 0, 0, ORDER_TIME_DAY, 0, "MM"),
                            "enviar compra limitada",
                            0,
                            TRADE_RETCODE_PLACED);
      else
         retcodeTradeAceito(trade.SellLimit(InpLote, preco, _Symbol, 0, 0, ORDER_TIME_DAY, 0, "MM"),
                            "enviar venda limitada",
                            0,
                            TRADE_RETCODE_PLACED);
   } else {
      double exposicaoProjetada = tipo == ORDER_TYPE_BUY_LIMIT
                                  ? posicao + volumePendente
                                  : posicao - volumePendente;
      if((tipo == ORDER_TYPE_BUY_LIMIT && exposicaoProjetada > InpPosMax + 1e-9)
         || (tipo == ORDER_TYPE_SELL_LIMIT && exposicaoProjetada < -InpPosMax - 1e-9)) {
         retcodeTradeAceito(trade.OrderDelete(ticket), "cancelar cotação por limite de posição", ticket);
         return;
      }

      if(MathAbs(preco - precoAtual) >= InpReajusteTicks * g_tick - 1e-9)
         retcodeTradeAceito(trade.OrderModify(ticket, preco, 0, 0, ORDER_TIME_DAY, 0),
                            "alterar cotação", ticket);
   }
}

//+------------------------------------------------------------------+
bool LerBook(DadosCotacao &cotacao, MqlBookInfo &book[]) {
   if(!MarketBookGet(_Symbol, book))  return false;
   int n = ArraySize(book);
   if(n == 0) return false;

   cotacao.melhorBid = 0;
   cotacao.melhorAsk = DBL_MAX;
   for(int i = 0; i < n; i++) {
      if(book[i].type == BOOK_TYPE_BUY)
         cotacao.melhorBid = MathMax(cotacao.melhorBid, book[i].price);
      else if(book[i].type == BOOK_TYPE_SELL)
         cotacao.melhorAsk = MathMin(cotacao.melhorAsk, book[i].price);
   }
   return cotacao.melhorBid > 0
       && cotacao.melhorAsk != DBL_MAX
       && cotacao.melhorAsk > cotacao.melhorBid;
}

//+------------------------------------------------------------------+
bool CalcularProfundidade(MqlBookInfo &book[], DadosCotacao &cotacao) {
   int n = ArraySize(book);
   cotacao.qb = 0;
   cotacao.qa = 0;
   for(int i = 0; i < n; i++) {
      if(book[i].type == BOOK_TYPE_BUY) {
         double nivel = (cotacao.melhorBid - book[i].price) / g_tick;
         if(nivel < InpTicksBook)
            cotacao.qb += MathExp(-InpLambda * nivel) * (double)book[i].volume;
      } else if(book[i].type == BOOK_TYPE_SELL) {
         double nivel = (book[i].price - cotacao.melhorAsk) / g_tick;
         if(nivel < InpTicksBook)
            cotacao.qa += MathExp(-InpLambda * nivel) * (double)book[i].volume;
      }
   }
   return cotacao.qb + cotacao.qa > 0;
}

//+------------------------------------------------------------------+
void CalcularSinais(DadosCotacao &cotacao) {
   double spread = cotacao.melhorAsk - cotacao.melhorBid;
   //--- 1) microprice: meio do book empurrado para o lado mais forte
   cotacao.desequilibrio = (cotacao.qb - cotacao.qa) / (cotacao.qb + cotacao.qa);
   cotacao.mid = (cotacao.melhorBid + cotacao.melhorAsk) / 2.0;
   cotacao.micro = cotacao.mid + InpAlpha * cotacao.desequilibrio * spread / 2.0;

   //--- 2) fluxo: quem agrediu mais nos últimos negócios
   cotacao.fluxo = (g_ewmaVol > 0) ? g_ewmaSinal / g_ewmaVol : 0;

   //--- 3) preço justo
   cotacao.justo = cotacao.micro + InpBeta * cotacao.fluxo;

   //--- 4) preço de reserva: desconta a posição que já tenho
   cotacao.posicao = PosLiquida();
   cotacao.reserva = cotacao.justo - InpK * cotacao.posicao;
}

//+------------------------------------------------------------------+
//--- 5) volatilidade recente (média móvel do quanto o meio se mexe)
void AtualizarVolatilidade(double mid){
   if(g_midAnt > 0)
      g_volat = InpDecaiVolat * g_volat + (1.0 - InpDecaiVolat) * MathAbs(mid - g_midAnt);
   g_midAnt = mid;
}

//+------------------------------------------------------------------+
void CalcularPrecosOrdens(DadosCotacao &cotacao){
   AtualizarVolatilidade(cotacao.mid);

   //--- 6) meia-distância entre reserva e cada cotação
   cotacao.delta = (InpCustoRT + InpMargem) / 2.0 + InpFatorVolat * g_volat;
   cotacao.precoBid = ParaBaixo(cotacao.reserva - cotacao.delta);
   cotacao.precoAsk = ParaCima(cotacao.reserva + cotacao.delta);

   //--- nunca cruza o book (ordem fica passiva)
   cotacao.precoBid = MathMin(cotacao.precoBid, cotacao.melhorAsk - g_tick);
   cotacao.precoAsk = MathMax(cotacao.precoAsk, cotacao.melhorBid + g_tick);
   if(cotacao.precoAsk <= cotacao.precoBid)
      cotacao.precoAsk = cotacao.precoBid + g_tick;
}

//+------------------------------------------------------------------+
//--- limita o preço da ordem de saída ao take profit configurado
void AplicarLimiteTakeProfit(DadosCotacao &cotacao){
   if(InpTakeProfitTicks > 0 && PositionSelect(_Symbol)) {
      double precoEntrada = PositionGetDouble(POSITION_PRICE_OPEN);
      if(cotacao.posicao > 0) {
         double precoMaximoSaida = ParaBaixo(precoEntrada + InpTakeProfitTicks * g_tick);
         cotacao.precoAsk = MathMin(cotacao.precoAsk, precoMaximoSaida);
         if(cotacao.precoAsk <= cotacao.precoBid)
            cotacao.precoBid = 0;
      } else if(cotacao.posicao < 0) {
         double precoMinimoSaida = ParaCima(precoEntrada - InpTakeProfitTicks * g_tick);
         cotacao.precoBid = MathMax(cotacao.precoBid, precoMinimoSaida);
         if(cotacao.precoAsk <= cotacao.precoBid)
            cotacao.precoAsk = 0;
      }
   }
}

//+------------------------------------------------------------------+
void RegistrarAmostra(DadosCotacao &cotacao){
   g_db.InsertSample(TimeCurrent(),
                     GetTickCount64(),
                     cotacao.melhorBid,
                     cotacao.melhorAsk,
                     cotacao.qb,
                     cotacao.qa,
                     cotacao.desequilibrio,
                     g_ewmaSinal,
                     g_ewmaVol,
                     cotacao.fluxo,
                     cotacao.mid,
                     cotacao.micro,
                     cotacao.justo,
                     cotacao.reserva,
                     cotacao.posicao,
                     g_volat,
                     cotacao.delta,
                     cotacao.precoBid,
                     cotacao.precoAsk);
}

//+------------------------------------------------------------------+
void AtualizarOrdensPorInventario(DadosCotacao &cotacao){
   AtualizarOrdem(ORDER_TYPE_BUY_LIMIT,
                  cotacao.precoBid,
                  cotacao.posicao);
   AtualizarOrdem(ORDER_TYPE_SELL_LIMIT,
                  cotacao.precoAsk,
                  cotacao.posicao);
}

//+------------------------------------------------------------------+
//| Coração do robô                                                  |
//+------------------------------------------------------------------+
void Recalcular(){
   //--- limita a frequência (evita excesso de mensagens à bolsa)
   uint agora = GetTickCount();
   if(agora - g_ultimo < (uint)InpIntervaloMs) return;
   g_ultimo = agora;

   if(!AplicarRisco()) return;

   MqlBookInfo book[];
   DadosCotacao cotacao;
   if(!LerBook(cotacao, book))
      return;

   if(cotacao.melhorAsk - cotacao.melhorBid > InpSpreadMaxTicks * g_tick){
      CancelarTodas(); // mercado "esquisito": sai de campo
      return;
   }

   if(!CalcularProfundidade(book, cotacao)) return;

   CalcularSinais(cotacao);
   CalcularPrecosOrdens(cotacao);
   AplicarLimiteTakeProfit(cotacao);
   RegistrarAmostra(cotacao);
   AtualizarOrdensPorInventario(cotacao);
}
//+------------------------------------------------------------------+
