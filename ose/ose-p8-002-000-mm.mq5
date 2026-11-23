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
//|            WIN      WDO                                          |
//|  CustoRT   2.5      0.25   (pontos, ida e volta, sem corretagem) |
//|  Margem    1.0      0.25                                         |
//|  Beta      2.0      0.5                                          |
//|  K         0.5      0.1                                          |
//+------------------------------------------------------------------+
#property copyright "Exemplo didático"
#property version   "1.00"
#property strict

#include <Trade/Trade.mqh>
#include <oslib/osc/Log.mqh>
#include <oslib/osc/data/osc_db_mm.mqh>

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
input double InpLambda         = 0.5;      // Quão rápido o peso cai nos níveis distantes
input double InpAlpha          = 1.0;      // Confiança no desequilíbrio do book (1 = padrão)
input double InpBeta           = 2.0;      // Pontos somados por unidade de fluxo
input double InpDecaiFluxo     = 0.95;     // Memória do fluxo (0.95 = lembra ~20 negócios)
input double InpK              = 0.5;      // Pontos de deslocamento por contrato de posição

//--- Cotação
input group "Cotação"
input double InpCustoRT        = 1.2;      // Custo ida e volta em pontos (taxas + corretagem) (win=0,5 e wdo = 2.5)
input double InpMargem         = 1.0;      // Lucro mínimo desejado em pontos
input double InpFatorVolat     = 1.0;      // Quanto afastar as cotações quando o mercado agita
input double InpDecaiVolat     = 0.98;     // Memória da volatilidade
input int    InpReajusteTicks  = 1;        // Só mexe na ordem se o preço mudar este nº de ticks
input int    InpIntervaloMs    = 200;      // Intervalo mínimo entre recálculos (ms)
input int    InpSpreadMaxTicks = 4;        // Se o spread passar disso, não cota
input double InpTamanhoTick    = 1;        // Multiplica o tamnho do tick original

//--- Saída
input group "Saída"
input int    InpTakeProfitTicks = 0;      // Limite do take profit em pontos; 0 desativa

//--- Horário e risco
input group "Horário e risco"
input string InpInicio         = "00:00";  // Começa a cotar (horário do servidor)
input string InpFim            = "22:00";  // Para de cotar e zera a posição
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

#define LOTE_TICKS 2000
#define MAX_TICKS 65536

//+------------------------------------------------------------------+
int MinutosHM(string s)
{
   return (int)StringToInteger(StringSubstr(s, 0, 2)) * 60
        + (int)StringToInteger(StringSubstr(s, 3, 2));
}

//+------------------------------------------------------------------+
int OnInit()
{
   if(AccountInfoInteger(ACCOUNT_TRADE_MODE) != ACCOUNT_TRADE_MODE_DEMO)
   {
      Print("Este EA foi configurado para coletar dados somente em conta demo");
      return INIT_FAILED;
   }

   if(InpIntervaloMs <= 0)
   {
      Print("Intervalo de recálculo deve ser positivo");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpTakeProfitTicks < 0)
   {
      Print("Take profit em pontos não pode ser negativo");
      return INIT_PARAMETERS_INCORRECT;
   }

   g_tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE)*InpTamanhoTick;
   if(g_tick <= 0)
   {
      Print("Tick inválido para ", _Symbol);
      return INIT_FAILED;
   }
   if(!MarketBookAdd(_Symbol))
   {
      Print("Falha ao abrir o book de ofertas de ", _Symbol);
      return INIT_FAILED;
   }
   if(!EventSetMillisecondTimer(InpIntervaloMs))
   {
      Print("Falha ao iniciar o temporizador de ", InpIntervaloMs, " ms");
      MarketBookRelease(_Symbol);
      return INIT_FAILED;
   }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFilling(ORDER_FILLING_RETURN); // padrão para ordens limite na B3
   g_minIni = MinutosHM(InpInicio);
   g_minFim = MinutosHM(InpFim);
   string dbname = "ose_mm_" + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN)) + ".sqlite";
   if(!g_db.OpenSession(dbname,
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
                        InpPerdaDiaria))
   {
      EventKillTimer();
      MarketBookRelease(_Symbol);
      return INIT_FAILED;
   }
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   if(g_db.SessionOpen())
   {
      CancelarTodas();
      MarketBookRelease(_Symbol);
      g_db.CloseSession(reason);
   }
}

//+------------------------------------------------------------------+
//| Estabelece a posição inicial sem processar negócios anteriores   |
//+------------------------------------------------------------------+
bool InicializarCursorTicks()
{
   MqlTick ultimo[];
   int copiados = CopyTicks(_Symbol, ultimo, COPY_TICKS_ALL, 0, 1);
   if(copiados < 0)
      return false;
   if(copiados == 0)
   {
      g_ultimoTickMsc = 0;
      g_ticksNoUltimoMsc = 0;
      return true;
   }

   long marco = ultimo[copiados - 1].time_msc;
   uint capacidade = LOTE_TICKS;
   while(true)
   {
      MqlTick ticks[];
      copiados = CopyTicks(_Symbol, ticks, COPY_TICKS_TRADE, (ulong)marco, capacidade);
      if(copiados < 0)
         return false;

      int noMarco = 0;
      while(noMarco < copiados && ticks[noMarco].time_msc == marco)
         noMarco++;

      if((uint)copiados < capacidade || noMarco < copiados)
      {
         g_ultimoTickMsc = marco;
         g_ticksNoUltimoMsc = noMarco;
         return true;
      }

      if(capacidade >= MAX_TICKS)
         return false;
      capacidade = (uint)MathMin((double)capacidade * 2.0, (double)MAX_TICKS);
   }
}

//+------------------------------------------------------------------+
//| Incorpora cada negócio uma única vez ao fluxo                    |
//+------------------------------------------------------------------+
bool AtualizarFluxoTicks()
{
   if(g_ultimoTickMsc < 0 && !InicializarCursorTicks())
      return false;

   long ultimoMsc = g_ultimoTickMsc;
   int quantidadeUltimoMsc = g_ticksNoUltimoMsc;
   double ewmaSinal = g_ewmaSinal;
   double ewmaVol = g_ewmaVol;
   uint capacidade = LOTE_TICKS;

   while(true)
   {
      long mscAntes = ultimoMsc;
      int quantidadeAntes = quantidadeUltimoMsc;
      MqlTick ticks[];
      int copiados = CopyTicks(_Symbol, ticks, COPY_TICKS_TRADE, (ulong)ultimoMsc, capacidade);
      if(copiados < 0)
         return false;
      if(copiados == 0)
         break;

      int ignorados = 0;
      for(int i = 0; i < copiados; i++)
      {
         if(ticks[i].time_msc < ultimoMsc)
            continue;
         if(ticks[i].time_msc == ultimoMsc && ignorados < quantidadeUltimoMsc)
         {
            ignorados++;
            continue;
         }
         if(ticks[i].time_msc > ultimoMsc)
         {
            ultimoMsc = ticks[i].time_msc;
            quantidadeUltimoMsc = 0;
         }
         if(ticks[i].time_msc == ultimoMsc)
            quantidadeUltimoMsc++;

         double sinal = 0;
         if((ticks[i].flags & TICK_FLAG_BUY)  != 0) sinal =  1.0;
         if((ticks[i].flags & TICK_FLAG_SELL) != 0) sinal = -1.0;
         if(sinal != 0 && ticks[i].volume > 0)
         {
            ewmaSinal = InpDecaiFluxo * ewmaSinal + sinal * (double)ticks[i].volume;
            ewmaVol   = InpDecaiFluxo * ewmaVol   +         (double)ticks[i].volume;
         }
      }

      if((uint)copiados < capacidade)
         break;
      if(ultimoMsc == mscAntes && quantidadeUltimoMsc == quantidadeAntes)
      {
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
void ProcessarEvento()
{
   if(!AtualizarFluxoTicks())
   {
      CancelarTodas();
      AplicarRisco();
      return;
   }
   Recalcular();
}

//+------------------------------------------------------------------+
void OnTimer()
{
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
                        const MqlTradeResult& result)
{
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0)
      return;
   if(!HistoryDealSelect(trans.deal))
   {
      Print("Falha ao consultar o deal ", trans.deal, ": ", GetLastError());
      return;
   }

   string symbol = HistoryDealGetString(trans.deal, DEAL_SYMBOL);
   if(symbol != _Symbol)
      return;

   long dealMagic = HistoryDealGetInteger(trans.deal, DEAL_MAGIC);
   g_db.InsertDeal(GetTickCount64(),
                   HistoryDealGetInteger(trans.deal, DEAL_TIME_MSC),
                   trans.deal,
                   (ulong)HistoryDealGetInteger(trans.deal, DEAL_ORDER),
                   (ulong)HistoryDealGetInteger(trans.deal, DEAL_POSITION_ID),
                   symbol,
                   dealMagic,
                   HistoryDealGetInteger(trans.deal, DEAL_TYPE),
                   HistoryDealGetInteger(trans.deal, DEAL_ENTRY),
                   HistoryDealGetInteger(trans.deal, DEAL_REASON),
                   HistoryDealGetDouble(trans.deal, DEAL_VOLUME),
                   HistoryDealGetDouble(trans.deal, DEAL_PRICE),
                   HistoryDealGetDouble(trans.deal, DEAL_PROFIT),
                   HistoryDealGetDouble(trans.deal, DEAL_COMMISSION),
                   HistoryDealGetDouble(trans.deal, DEAL_SWAP),
                   HistoryDealGetDouble(trans.deal, DEAL_FEE),
                   dealMagic == InpMagic ? 1 : 0);
}

//+------------------------------------------------------------------+
//| Arredondamento ao tick                                           |
//+------------------------------------------------------------------+
double ParaBaixo(double p) { return MathFloor(p / g_tick + 1e-9) * g_tick; }
double ParaCima(double p)  { return MathCeil (p / g_tick - 1e-9) * g_tick; }

//+------------------------------------------------------------------+
//| Posição líquida: positivo = comprado, negativo = vendido         |
//+------------------------------------------------------------------+
double PosLiquida()
{
   if(!PositionSelect(_Symbol))
      return 0;
   double v = PositionGetDouble(POSITION_VOLUME);
   return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? v : -v;
}

//+------------------------------------------------------------------+
//| Resultado do dia em R$ (realizado + posição aberta)              |
//+------------------------------------------------------------------+
double ResultadoDia()
{
   datetime inicioDia = StringToTime(TimeToString(TimeCurrent(), TIME_DATE));
   double r = 0;
   if(HistorySelect(inicioDia, TimeCurrent()))
   {
      int n = HistoryDealsTotal();
      for(int i = 0; i < n; i++)
      {
         ulong tk = HistoryDealGetTicket(i);
         if(tk == 0) continue;
         if(HistoryDealGetString(tk, DEAL_SYMBOL) != _Symbol) continue;
         if(HistoryDealGetInteger(tk, DEAL_MAGIC) != InpMagic) continue;
         r += HistoryDealGetDouble(tk, DEAL_PROFIT)
            + HistoryDealGetDouble(tk, DEAL_COMMISSION)
            + HistoryDealGetDouble(tk, DEAL_SWAP)
            + HistoryDealGetDouble(tk, DEAL_FEE);
      }
   }
   if(PositionSelect(_Symbol))
      r += PositionGetDouble(POSITION_PROFIT);
   return r;
}

//+------------------------------------------------------------------+
void CancelarTodas()
{
   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong tk = OrderGetTicket(i);
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      trade.OrderDelete(tk);
   }
}

//+------------------------------------------------------------------+
void ZerarPosicao()
{
   if(PositionSelect(_Symbol))
      trade.PositionClose(_Symbol);
}

//+------------------------------------------------------------------+
//| Aplica os limites de horário e de perda                           |
//+------------------------------------------------------------------+
bool AplicarRisco()
{
   MqlDateTime d;
   TimeToStruct(TimeCurrent(), d);
   int minutos = d.hour * 60 + d.min;

   if(g_parado && d.day_of_year != g_diaParado)
      g_parado = false;

   if(minutos >= g_minFim)
   {
      CancelarTodas();
      ZerarPosicao();
      return false;
   }
   if(minutos < g_minIni || g_parado)
   {
      CancelarTodas();
      return false;
   }

   if(ResultadoDia() <= -InpPerdaDiaria)
   {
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
void AtualizarOrdem(ENUM_ORDER_TYPE tipo, double preco)
{
   ulong  ticket     = 0;
   double precoAtual = 0;

   for(int i = OrdersTotal() - 1; i >= 0; i--)
   {
      ulong tk = OrderGetTicket(i);
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      if((ENUM_ORDER_TYPE)OrderGetInteger(ORDER_TYPE) != tipo) continue;
      ticket     = tk;
      precoAtual = OrderGetDouble(ORDER_PRICE_OPEN);
      break;
   }

   if(preco <= 0)
   {
      if(ticket > 0) trade.OrderDelete(ticket);
      return;
   }

   preco = NormalizeDouble(preco, _Digits);

   if(ticket == 0)
   {
      if(tipo == ORDER_TYPE_BUY_LIMIT)
         trade.BuyLimit(InpLote, preco, _Symbol, 0, 0, ORDER_TIME_DAY, 0, "MM");
      else
         trade.SellLimit(InpLote, preco, _Symbol, 0, 0, ORDER_TIME_DAY, 0, "MM");
   }
   else if(MathAbs(preco - precoAtual) >= InpReajusteTicks * g_tick - 1e-9)
   {
      trade.OrderModify(ticket, preco, 0, 0, ORDER_TIME_DAY, 0);
   }
}

//+------------------------------------------------------------------+
//| Coração do robô                                                  |
//+------------------------------------------------------------------+
void Recalcular()
{
   //--- limita a frequência (evita excesso de mensagens à bolsa)
   uint agora = GetTickCount();
   if(agora - g_ultimo < (uint)InpIntervaloMs)
      return;
   g_ultimo = agora;

   if(!AplicarRisco())
      return;

   //--- lê o book
   MqlBookInfo book[];
   if(!MarketBookGet(_Symbol, book))
      return;
   int n = ArraySize(book);
   if(n == 0)
      return;

   double melhorBid = 0;
   double melhorAsk = DBL_MAX;
   for(int i = 0; i < n; i++)
   {
      if(book[i].type == BOOK_TYPE_BUY)
         melhorBid = MathMax(melhorBid, book[i].price);
      else if(book[i].type == BOOK_TYPE_SELL)
            melhorAsk = MathMin(melhorAsk, book[i].price);
   }
   if(melhorBid <= 0 || melhorAsk == DBL_MAX || melhorAsk <= melhorBid)
      return;

   double spread = melhorAsk - melhorBid;
   if(spread > InpSpreadMaxTicks * g_tick)
   {
      CancelarTodas(); // mercado "esquisito": sai de campo
      return;
   }

   //--- força de compradores (qb) e vendedores (qa) no topo do book
   double qb = 0, qa = 0;
   for(int i = 0; i < n; i++)
   {
      if(book[i].type == BOOK_TYPE_BUY)
      {
         double nivel = (melhorBid - book[i].price) / g_tick; // 0 = topo
         if(nivel < InpTicksBook)
            qb += MathExp(-InpLambda * nivel) * (double)book[i].volume;

         // Print("i: ", i, " nivel= ", nivel, " BOOK_TYPE_BUY price= ", book[i].price, " VOL= ", book[i].volume, " qb=", qb);
      }
      else if(book[i].type == BOOK_TYPE_SELL)
      {
         double nivel = (book[i].price - melhorAsk) / g_tick;
         if(nivel < InpTicksBook)
            qa += MathExp(-InpLambda * nivel) * (double)book[i].volume;

         // Print("i: ", i, " nivel= ", nivel, " BOOK_TYPE_SELL price= ", book[i].price, " VOL= ", book[i].volume, " qa=", qa);
      }
   }
   if(qb + qa <= 0)
      return;

   //--- 1) microprice: meio do book empurrado para o lado mais forte
   double I     = (qb - qa) / (qb + qa);          // -1 ... +1
   double mid   = (melhorBid + melhorAsk) / 2.0;
   double micro = mid + InpAlpha * I * spread / 2.0;

   //--- 2) fluxo: quem agrediu mais nos últimos negócios
   double F = (g_ewmaVol > 0) ? g_ewmaSinal / g_ewmaVol : 0; // -1 ... +1

   //--- 3) preço justo
   double justo = micro + InpBeta * F;

   //--- 4) preço de reserva: desconta a posição que já tenho
   double q       = PosLiquida();
   double reserva = justo - InpK * q;

   //--- 5) volatilidade recente (média móvel do quanto o meio se mexe)
   if(g_midAnt > 0)
      g_volat = InpDecaiVolat * g_volat + (1.0 - InpDecaiVolat) * MathAbs(mid - g_midAnt);
   g_midAnt = mid;

   //--- 6) meia-distância entre reserva e cada cotação
   double delta = (InpCustoRT + InpMargem) / 2.0 + InpFatorVolat * g_volat;

   double precoBid = ParaBaixo(reserva - delta);
   double precoAsk = ParaCima (reserva + delta);

   //--- nunca cruza o book (ordem fica passiva)
   precoBid = MathMin(precoBid, melhorAsk - g_tick);
   precoAsk = MathMax(precoAsk, melhorBid + g_tick);
   if(precoAsk <= precoBid)
      precoAsk = precoBid + g_tick;

   //--- limita o preço da ordem de saída ao take profit configurado
   if(InpTakeProfitTicks > 0 && PositionSelect(_Symbol))
   {
      double precoEntrada = PositionGetDouble(POSITION_PRICE_OPEN);
      if(q > 0)
      {
         double precoMaximoSaida = ParaBaixo(precoEntrada + InpTakeProfitTicks * g_tick);
         precoAsk = MathMin(precoAsk, precoMaximoSaida);
         if(precoAsk <= precoBid)
            precoBid = 0;
      }
      else if(q < 0)
      {
         double precoMinimoSaida = ParaCima(precoEntrada - InpTakeProfitTicks * g_tick);
         precoBid = MathMax(precoBid, precoMinimoSaida);
         if(precoAsk <= precoBid)
            precoAsk = 0;
      }
   }

   g_db.InsertSample(TimeCurrent(),
                     GetTickCount64(),
                     melhorBid,
                     melhorAsk,
                     qb,
                     qa,
                     I,
                     g_ewmaSinal,
                     g_ewmaVol,
                     F,
                     mid,
                     micro,
                     justo,
                     reserva,
                     q,
                     g_volat,
                     delta,
                     precoBid,
                     precoAsk);

   //--- limite de inventário: só cota o lado que não estoura a posição máxima
   bool podeComprar = (q + InpLote <=  InpPosMax);
   bool podeVender  = (q - InpLote >= -InpPosMax);

   AtualizarOrdem(ORDER_TYPE_BUY_LIMIT,  podeComprar ? precoBid : 0);
   AtualizarOrdem(ORDER_TYPE_SELL_LIMIT, podeVender  ? precoAsk : 0);
}
//+------------------------------------------------------------------+
