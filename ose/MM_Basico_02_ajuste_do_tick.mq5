//+------------------------------------------------------------------+
//| MM_Basico.mq5                                                    |
//| Market maker passivo (versão didática) - WIN / WDO / ES / NQ     |
//|                                                                  |
//| NOVIDADES DESTA VERSÃO                                           |
//|  1) Grade: o robô enxerga o mercado como se o tick fosse         |
//|     InpMultTick vezes maior (1 = tick original).                 |
//|     Preços das ordens sempre caem em múltiplos da grade e o      |
//|     book é somado em "baldes" do tamanho da grade.               |
//|     As ordens são enviadas no ativo REAL.                        |
//|  2) Parâmetros de distância em TICKS (não mais em pontos), para  |
//|     ficarem comparáveis entre instrumentos.                      |
//|                                                                  |
//| UNIDADES                                                         |
//|  - "tick real"   = menor variação de preço do ativo              |
//|  - "tick da grade" = InpMultTick x tick real                     |
//|  - InpCustoRTMoeda   -> em DINHEIRO (moeda da conta), por        |
//|                         contrato, ida e volta. O robô converte   |
//|                         para preço usando o valor do tick.       |
//|  - InpMargemTicks, InpBetaTicks, InpKTicks, InpReajusteTicks,    |
//|    InpSpreadMaxTicks, InpTicksBook -> em ticks DA GRADE          |
//|                                                                  |
//| Requisitos:                                                      |
//|  - Conta NETTING (padrão da B3)                                  |
//|  - Rodar no gráfico do contrato vigente                          |
//|  - Testar em CONTA DEMO: o book não funciona no Strategy Tester  |
//|                                                                  |
//| Valores iniciais sugeridos (ajuste com seus dados):              |
//|               WIN     WDO     ES      NQ                         |
//|  CustoMoeda   0.50    2.50    4.00    4.00  (por contrato, ida   |
//|                (R$)   (R$)    (US$)   (US$)  e volta; estimativas|
//|                                              suas a confirmar)  |
//|  Margem       0.2     0.5     0.2     0.2   (ticks da grade)    |
//|  Beta         0.4     1.0     0.4     0.4   (ticks da grade)    |
//|  K            0.1     0.2     0.2     0.2   (ticks da grade)    |
//+------------------------------------------------------------------+
#property copyright "Exemplo didático"
#property version   "2.00"
#property strict

#include <Trade/Trade.mqh>
CTrade trade;

//--- Grade
input group "Grade (tick usado pela estratégia)"
input double InpMultTick       = 1.0;      // Quantas vezes o tick real (>0). 1 = original; 4 = grade de 4 ticks

//--- Operação
input group "Operação"
input double InpLote           = 1;        // Lote por ordem (contratos)
input double InpPosMax         = 3;        // Posição máxima comprada ou vendida (1 = "sardinha")
input long   InpMagic          = 20261026; // Número mágico (identifica as ordens do robô)

//--- Preço justo
input group "Preço justo"
input int    InpTicksBook      = 5;        // Profundidade do book lida (em ticks DA GRADE a partir do topo)
input double InpLambda         = 0.5;      // Quão rápido o peso cai nos níveis distantes
input double InpAlpha          = 1.0;      // Confiança no desequilíbrio do book (1 = padrão)
input double InpBetaTicks      = 0.4;      // Ticks da grade somados por unidade de fluxo
input double InpDecaiFluxo     = 0.95;     // Memória do fluxo (0.95 = lembra ~20 negócios)
input double InpKTicks         = 0.1;      // Ticks da grade de deslocamento por contrato de posição

//--- Cotação
input group "Cotação"
input double InpCustoRTMoeda   = 0.50;     // Custo ida e volta POR CONTRATO (taxas + corretagem), na moeda da conta
input double InpMargemTicks    = 0.2;      // Lucro mínimo desejado em ticks DA GRADE
input double InpFatorVol       = 1.0;      // Quanto afastar as ordens quando o mercado agita (sem unidade)
input double InpDecaiVol       = 0.98;     // Memória da volatilidade
input bool   InpVolSoNaEntrada = true;     // true: volatilidade afasta só a ORDEM DE ENTRADA (a saída usa custo + margem)
input double InpReajusteTicks  = 1.0;      // Só mexe na ordem se o preço mudar este nº de ticks DA GRADE
input int    InpIntervaloMs    = 200;      // Intervalo mínimo entre recálculos (ms)
input double InpSpreadMaxTicks = 4.0;      // Se o spread real passar disso (ticks DA GRADE), não cota

//--- Horário e risco
input group "Horário e risco"
input string InpInicio         = "09:15";  // Começa a cotar (horário do servidor)
input string InpFim            = "17:30";  // Para de cotar e zera a posição
input double InpPerdaDiaria    = 300.0;    // Perda máxima no dia (moeda da conta). Atingiu: para tudo

//--- Estado interno
double g_tick       = 0;     // tick real do ativo (em pontos de preço)
double g_passo      = 0;     // tick da grade = InpMultTick x g_tick (em pontos de preço)
double g_custoPts   = 0;     // custo ida e volta convertido de dinheiro para pontos de preço
double g_ewmaSinal  = 0;     // soma ponderada de (sinal x volume) dos negócios
double g_ewmaVol    = 0;     // soma ponderada do volume dos negócios
double g_vol        = 0;     // volatilidade recente do preço (em pontos de preço)
double g_midAnt     = 0;     // meio do book na leitura anterior
uint   g_ultimo     = 0;     // instante do último recálculo
bool   g_parado     = false; // true = stop diário acionado
int    g_diaParado  = -1;    // dia do ano em que o stop foi acionado
int    g_minIni     = 0;     // início em minutos desde 00:00
int    g_minFim     = 0;     // fim em minutos desde 00:00

//+------------------------------------------------------------------+
int MinutosHM(string s)
{
   return (int)StringToInteger(StringSubstr(s, 0, 2)) * 60
        + (int)StringToInteger(StringSubstr(s, 3, 2));
}

//+------------------------------------------------------------------+
int OnInit()
{
   if(InpMultTick <= 0.0)
   {
      Print("InpMultTick precisa ser maior que zero.");
      return INIT_PARAMETERS_INCORRECT;
   }

   g_tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(g_tick <= 0)
   {
      Print("Tick inválido para ", _Symbol);
      return INIT_FAILED;
   }
   g_passo = InpMultTick * g_tick;

   if(InpCustoRTMoeda < 0.0)
   {
      Print("InpCustoRTMoeda não pode ser negativo.");
      return INIT_PARAMETERS_INCORRECT;
   }

   // Custo: dinheiro -> pontos de preço (usa o valor financeiro de 1 tick do ativo)
   double valorTick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(valorTick <= 0)
   {
      Print("Valor do tick inválido para ", _Symbol, ". Não consigo converter o custo.");
      return INIT_FAILED;
   }
   g_custoPts = InpCustoRTMoeda / valorTick * g_tick;

   if(InpMultTick < 1.0)
      Print("Aviso: InpMultTick < 1. Os preços continuam limitados ao tick real, ",
            "então o efeito prático é o de InpMultTick = 1.");

   if(!MarketBookAdd(_Symbol))
   {
      Print("Falha ao abrir o book de ofertas de ", _Symbol);
      return INIT_FAILED;
   }
   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFilling(ORDER_FILLING_RETURN); // padrão para ordens limite na B3
   g_minIni = MinutosHM(InpInicio);
   g_minFim = MinutosHM(InpFim);

   // Confere as conversões de ticks para pontos de preço
   Print(StringFormat("MM_Basico | %s | tick real=%.5f (vale %.2f) | grade=%.5f (%.2fx)",
                      _Symbol, g_tick, valorTick, g_passo, InpMultTick));
   Print(StringFormat("MM_Basico | custo %.2f = %.5f pontos = %.3f ticks reais | "
                      "margem=%.5f | beta=%.5f | K=%.5f por contrato (pontos de preço)",
                      InpCustoRTMoeda, g_custoPts, g_custoPts / g_tick,
                      InpMargemTicks * g_passo, InpBetaTicks * g_passo, InpKTicks * g_passo));
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   CancelarTodas();
   MarketBookRelease(_Symbol);
}

//+------------------------------------------------------------------+
//| Cada negócio novo: atualiza o "fluxo" (quem está agredindo)       |
//+------------------------------------------------------------------+
void OnTick()
{
   MqlTick t;
   if(SymbolInfoTick(_Symbol, t))
   {
      double sinal = 0;
      if((t.flags & TICK_FLAG_BUY)  != 0) sinal =  1.0; // comprador agrediu
      if((t.flags & TICK_FLAG_SELL) != 0) sinal = -1.0; // vendedor agrediu
      if(sinal != 0 && t.volume > 0)
      {
         g_ewmaSinal = InpDecaiFluxo * g_ewmaSinal + sinal * (double)t.volume;
         g_ewmaVol   = InpDecaiFluxo * g_ewmaVol   + (double)t.volume;
      }
   }
   Recalcular();
}

//+------------------------------------------------------------------+
//| Cada mudança no book                                             |
//+------------------------------------------------------------------+
void OnBookEvent(const string &simbolo)
{
   if(simbolo == _Symbol)
      Recalcular();
}

//+------------------------------------------------------------------+
//| Arredondamentos                                                  |
//|  Snap*  : leva o preço para um tick REAL válido                  |
//|  Para*  : leva o preço para a GRADE e depois para tick real      |
//|           (com grade = tick real, é o arredondamento original)   |
//|  K*     : índice do "balde" da grade onde um preço cai           |
//+------------------------------------------------------------------+
double SnapBaixo(double p) { return MathFloor(p / g_tick + 1e-9) * g_tick; }
double SnapCima (double p) { return MathCeil (p / g_tick - 1e-9) * g_tick; }

double ParaBaixo(double p) { return SnapBaixo(MathFloor(p / g_passo + 1e-9) * g_passo); }
double ParaCima (double p) { return SnapCima (MathCeil (p / g_passo - 1e-9) * g_passo); }

double KBaixo(double p) { return MathFloor(p / g_passo + 1e-9); } // lado comprador
double KCima (double p) { return MathCeil (p / g_passo - 1e-9); } // lado vendedor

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
//| Resultado do dia (realizado + posição aberta), na moeda da conta |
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
   else if(MathAbs(preco - precoAtual) >= InpReajusteTicks * g_passo - 1e-9)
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

   //--- horário
   MqlDateTime d;
   TimeToStruct(TimeCurrent(), d);
   int minutos = d.hour * 60 + d.min;

   if(g_parado && d.day_of_year != g_diaParado)
      g_parado = false; // novo dia, libera o robô

   if(minutos >= g_minFim)
   {
      CancelarTodas();
      ZerarPosicao();
      return;
   }
   if(minutos < g_minIni || g_parado)
   {
      CancelarTodas();
      return;
   }

   //--- stop diário
   if(ResultadoDia() <= -InpPerdaDiaria)
   {
      g_parado    = true;
      g_diaParado = d.day_of_year;
      CancelarTodas();
      ZerarPosicao();
      Print("Stop diário acionado. Robô parado até amanhã.");
      return;
   }

   //--- lê o book real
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

   double spreadReal = melhorAsk - melhorBid;
   if(spreadReal > InpSpreadMaxTicks * g_passo)
   {
      CancelarTodas(); // mercado "esquisito": sai de campo
      return;
   }

   //--- book agregado em baldes do tamanho da grade
   double kBid = KBaixo(melhorBid);          // balde do melhor bid
   double kAsk = KCima(melhorAsk);           // balde do melhor ask
   double spreadGrade = (kAsk - kBid) * g_passo;
   if(spreadGrade <= 0)
      return;

   //--- força de compradores (qb) e vendedores (qa) no topo do book
   double qb = 0, qa = 0;
   for(int i = 0; i < n; i++)
   {
      if(book[i].type == BOOK_TYPE_BUY)
      {
         double nivel = kBid - KBaixo(book[i].price);   // 0 = balde do topo
         if(nivel < InpTicksBook)
            qb += MathExp(-InpLambda * nivel) * (double)book[i].volume;
      }
      else if(book[i].type == BOOK_TYPE_SELL)
      {
         double nivel = KCima(book[i].price) - kAsk;
         if(nivel < InpTicksBook)
            qa += MathExp(-InpLambda * nivel) * (double)book[i].volume;
      }
   }
   if(qb + qa <= 0)
      return;

   //--- 1) microprice: meio do book empurrado para o lado mais forte
   double I     = (qb - qa) / (qb + qa);          // -1 ... +1
   double mid   = (melhorBid + melhorAsk) / 2.0;
   double micro = mid + InpAlpha * I * spreadGrade / 2.0;

   //--- 2) fluxo: quem agrediu mais nos últimos negócios
   double F = (g_ewmaVol > 0) ? g_ewmaSinal / g_ewmaVol : 0; // -1 ... +1

   //--- 3) preço justo (Beta vem em ticks da grade; converte para preço)
   double justo = micro + InpBetaTicks * F * g_passo;

   //--- 4) preço de reserva: desconta a posição que já tenho
   double q       = PosLiquida();
   double reserva = justo - InpKTicks * q * g_passo;

   //--- 5) volatilidade recente (média móvel do quanto o meio se mexe)
   if(g_midAnt > 0)
      g_vol = InpDecaiVol * g_vol + (1.0 - InpDecaiVol) * MathAbs(mid - g_midAnt);
   g_midAnt = mid;

   //--- 6) meia-distância entre a reserva e cada cotação (em preço)
   //    deltaBase: cobre custo (convertido de dinheiro) + margem (ticks da grade)
   //    deltaVol : extra por volatilidade
   //    Ordem de ENTRADA = a que abre ou aumenta posição (leva deltaVol)
   //    Ordem de SAÍDA   = a que reduz posição (só deltaBase, para sair mais rápido)
   double deltaBase = (g_custoPts + InpMargemTicks * g_passo) / 2.0;
   double deltaVol  = InpFatorVol * g_vol;

   double deltaBid = deltaBase + deltaVol;
   double deltaAsk = deltaBase + deltaVol;
   if(InpVolSoNaEntrada)
   {
      if(q < 0) deltaBid = deltaBase;   // vendido: a compra é a saída
      if(q > 0) deltaAsk = deltaBase;   // comprado: a venda é a saída
   }

   //--- nunca cruza o book real (ordem fica passiva) e arredonda para a grade
   double precoBid = ParaBaixo(MathMin(reserva - deltaBid, melhorAsk - g_tick));
   double precoAsk = ParaCima (MathMax(reserva + deltaAsk, melhorBid + g_tick));
   if(precoAsk <= precoBid)
      precoAsk = ParaCima(precoBid + g_passo);

   //--- limite de inventário: só cota o lado que não estoura a posição máxima
   bool podeComprar = (q + InpLote <=  InpPosMax);
   bool podeVender  = (q - InpLote >= -InpPosMax);

   AtualizarOrdem(ORDER_TYPE_BUY_LIMIT,  podeComprar ? precoBid : 0);
   AtualizarOrdem(ORDER_TYPE_SELL_LIMIT, podeVender  ? precoAsk : 0);
}
//+------------------------------------------------------------------+
