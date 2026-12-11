//+------------------------------------------------------------------+
//| MM_Basico.mq5                                                    |
//| Market maker passivo (versão didática) para WIN / WDO na B3      |
//|                                                                  |
//| Requisitos:                                                      |
//|  - Conta NETTING (padrão da B3)                                  |
//|  - Rodar no gráfico do contrato vigente (ex.: WINZ26)            |
//|  - Validar inicialmente em conta demo: sem book no Tester        |
//|                                                                  |
//| Valores iniciais sugeridos (ajuste com seus dados):              |
//|                WIN   WDO   MES                                                |
//| CustoRT        0.5   2.50  1.20  moeda da conta: ida e volta, sem corretagem  |
//| Margem         1.0   1.0   1.0   boxticks: quanto queremos ganhar em          |
//| Beta           1.0   1.0   1.0   boxticks: por unidade de fluxo               |
//| K              1.0   1.0   1.0   boxticks: por volume na posicao              |
//| DecaiFluxo     0.95  0.95  0.99  Mais negócios, mais memória                  | // todo: ver se eh melhor aumentar junto com a grade
//| DecaiVolat     0.98  0,98  0,99  Mais negócios, mais memória                  | // todo: igual ao anterior
//| SpreadMaxTicks 4     4     3     boxticks:                                    |
//|                                                                               |
//|                                                                               |
//| 1 Tick         5.0   0.50                                                     |
//| 1 Pto          1.0   0.001                                                    |
//| 1 Tick         5 Pt  0.5 Pt                                                   |
//| 1 Tick(R$)     1,0    5,0                                                     |
//| 1 Pto(R$)      0,20  10,0                                                     |
//|                                                                               |
//+-------------------------------------------------------------------------------+
#property copyright "Market Maker preco justo boxtick"
#property version   "2.00"
#property strict

#define MM_EA_VERSION "2.00"
#define MM_EMA_PERIOD 20
#define MM_ATR_PERIOD 14
#define MM_EMA_SLOPE_BARS 3
#include <Trade/Trade.mqh>
#include <oslib/osc/Log.mqh>
#include <oslib/osc/data/osc_db_mm_p8_002_000.mqh>
#include <oslib/osc/osc_saldo_diario.mqh>

//--- Operação
CTrade trade;
osc_db_mm_p8_002_000 g_db;
//--- Grade
input group "=== GRADE BOXTICK ==="
input double InpMultTick       = 1.0;      // Quantas vezes o tick real 1 = original; 4 = grade de 4 ticks

input group "=== OPERACAO ==="
input double InpLote           = 1;        // Lote por ordem (contratos)
input double InpPosMax         = 1;        // Posição máxima comprada ou vendida
input long   InpMagic          = 20261026; // Número mágico (identifica as ordens do robô)

//--- PRECO JUSTO
input group "=== PRECO JUSTO ==="
input int    InpTicksBook      = 10;       // Profundidade do book em boxticks a partir do topo
input double InpLambda         = 0.5;      // Lambda:Quão rápido o peso cai nos níveis distantes
input double InpAlpha          = 1.0;      // Alpha:Confiança no desequilíbrio do book (1 = padrão)
input double InpBetaTicks      = 1.0;      // Beta:boxticks somados por unidade de fluxo
input double InpDecaiFluxo     = 0.95;     // DecaiFluxo: Memória do fluxo (0.95 = lembra ~20 negócios)
input double InpKTicks         = 1.0;      // K:boxticks de deslocamento por contrato de posição

//--- COTACAO
input group "=== COTACAO ==="
input double InpCustoRTMoeda   = 2.5;      // CustoRT($): Custo ida e volta por contrato na moeda da conta (win=0,5 e wdo = 2.5)
input double InpMargemTicks    = 1.0;      // Margem(boxticks): Lucro mínimo desejado
input double InpFatorVolat     = 1.0;      // FatorVolat:Quanto afastar as cotações quando o mercado agita
input double InpDecaiVolat     = 0.98;     // DecaiVolat:Memória da volatilidade
input bool   InpVolSoNaEntrada = false;    // se true: volatilidade afasta só a ORDEM DE ENTRADA (a saída usa custo + margem)
input double InpReajusteTicks  = 1.0;      // ReajusteTicks(boxticks):Só mexe na ordem se o preço mudar este nº de boxticks
input int    InpIntervaloMs    = 200;      // IntervaloMs:Intervalo mínimo entre recálculos (ms)
input int    InpSpreadMaxTicks = 2;        // SpreadMaxTicks(boxticks):Se o spread passar disso, não cota

input group "=== PREMISSAS DE ANALISE ==="
input int    InpPedagioAmbienteTesteMs = 0; // Pedagio(ms) Delay antes de envio de oerdens (contas demo)
input double InpPedagioFila = 3.0; // Pedágio($) por contrato, deduzido do saldo do painel e gravado no SQLite
input double InpTarifa      = 2.0; // TARIFA($): Custo adicional por contrato (ida e volta), na moeda da conta

input group "=== BANCO DE DADOS ==="
input bool InpGravarSessaoBanco = false; // Grava a sessão e os eventos no SQLite
input string InpPrefixoAtivo = ""; // Vazio usa os três primeiros caracteres do símbolo

//--- Horário e risco
input group "Horário e risco"
input string InpInicio         = "09:15";  // Começa a cotar (horário do servidor)
input string InpFim            = "18:00";  // Para de cotar e zera a posição
input double InpPerdaDiaria    = 300.0;    // Perda($) máxima no dia. Atingiu: para tudo

enum ENUM_MM_QUEUE_PENALTY_UNIT{ MM_PENALTY_PER_CONTRACT = 1 };

//--- Estado interno
double g_tick       = 0;     // tick real do ativo
double g_passo      = 0;     // tick da grade = InpMultTick x g_tick (em pontos de preço)
double g_custoPts   = 0;     // custo ida e volta convertido de dinheiro para pontos de preço
double g_ewmaSinal  = 0;     // soma ponderada de (sinal x volume) dos negócios
double g_ewmaVol    = 0;     // soma ponderada do volume dos negócios
double g_volat      = 0;     // volatilidade recente do preço (em pontos)
double g_midAnt     = 0;     // meio do book na leitura anterior
uint   g_ultimo     = 0;     // instante do último recálculo
bool   g_parado     = false; // true = stop diário acionado
bool   g_eaInicializado = false; // indica que recursos de mercado foram inicializados
int    g_diaParado  = -1;    // dia do ano em que o stop foi acionado
int    g_minIni     = 0;     // início em minutos desde 00:00
int    g_minFim     = 0;     // fim em minutos desde 00:00
long   g_ultimoTickMsc = -1; // time_msc do último tick consumido
int    g_ticksNoUltimoMsc = 0; // ticks já consumidos nesse milissegundo
uint   g_ultimaAtualizacaoPainel = 0;
int    g_atrHandle = INVALID_HANDLE;
int    g_emaHandle = INVALID_HANDLE;
datetime g_ultimaBarraIndicador = 0;
ulong  g_ultimaTentativaIndicadorMs = 0;
osc_mm_sample_signals g_sinais;
osc_mm_health_data g_saude;
double g_volatMidAnterior = 0;
double g_somaVolat1s = 0;
double g_somaVolat5s = 0;
double g_somaVolat30s = 0;
long   g_inicioVolat1s = 0;
long   g_inicioVolat5s = 0;
long   g_inicioVolat30s = 0;
long   g_totalRetornosVolat = 0;
int    g_capacidadeRetornosVolat = 0;
ulong  g_tempoRetornoVolat[];
double g_valorRetornoVolat[];

#define LOTE_TICKS 2000
#define MAX_TICKS 65536

struct DadosCotacao{
   double melhorBid;
   double melhorAsk;
   double kBid; // balde do melhor bid
   double kAsk; // balde do melhor ask
   double spread;
   double spreadGrade;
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

DadosCotacao g_cotacao;
osc_saldo_diario g_saldoDiario;

//+------------------------------------------------------------------+
int minutosHM(string s){
   return (int)StringToInteger(StringSubstr(s, 0, 2)) * 60
        + (int)StringToInteger(StringSubstr(s, 3, 2));
}

//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
int validarParametrosInicializacao(){
   ENUM_ACCOUNT_MARGIN_MODE modoMargem = (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(modoMargem != ACCOUNT_MARGIN_MODE_RETAIL_NETTING
      && modoMargem != ACCOUNT_MARGIN_MODE_EXCHANGE) {
      Print("ERRO: este EA requer uma conta netting; contas hedging não são suportadas");
      return INIT_FAILED;
   }

   if(InpIntervaloMs <= 0) {
      Print("Intervalo de recálculo deve ser positivo");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpTarifa < 0) {
      Print("TARIFA não pode ser negativa");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpPedagioFila < 0) {
      Print("Pedágio de fila não pode ser negativo");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpPedagioAmbienteTesteMs < 0) {
      Print("Pedágio do ambiente de teste não pode ser negativo");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpGravarSessaoBanco && !g_db.DatabasePrefixValid(InpPrefixoAtivo, _Symbol)) {
      Print("Prefixo do banco inválido; use somente letras, números, hífen ou sublinhado");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpMultTick < 1.0) {
      Print("InpMultTick precisa ser maior ou igual a 1.");
      return INIT_PARAMETERS_INCORRECT;
   }

   if(InpCustoRTMoeda < 0.0){
      Print("InpCustoRTMoeda não pode ser negativo.");
      return INIT_PARAMETERS_INCORRECT;
   }

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
bool inicializarMercado() {
   g_tick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(g_tick <= 0) {
      Print("Tick inválido para ", _Symbol);
      return false;
   }
  // =====================
   g_passo = InpMultTick * g_tick;
   // Custo: dinheiro -> pontos de preço (usa o valor financeiro de 1 tick do ativo)
   double valorTick = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(valorTick <= 0){
      Print("Valor do tick inválido para ", _Symbol, ". Não consigo converter o custo.");
      return false;
   }
   g_custoPts = InpCustoRTMoeda / valorTick * g_tick;
  // =====================

   if(!MarketBookAdd(_Symbol)) {
      Print("Falha ao abrir o book de ofertas de ", _Symbol);
      return false;
   }
   if(!EventSetMillisecondTimer(InpIntervaloMs)) {
      Print("Falha ao iniciar o temporizador de ", InpIntervaloMs, " ms");
      MarketBookRelease(_Symbol);
      return false;
   }

   // Confere as conversões de ticks para pontos de preço
   Print(StringFormat("MM_Basico | %s | tick real=%.5f (vale %.2f) | grade=%.5f (%.2fx)",
                      _Symbol, g_tick, valorTick, g_passo, InpMultTick));
   Print(StringFormat("MM_Basico | custo %.2f = %.5f pontos = %.3f ticks reais | "
                      "margem=%.5f | beta=%.5f | K=%.5f por contrato (pontos de preço)",
                      InpCustoRTMoeda, g_custoPts, g_custoPts / g_tick,
                      InpMargemTicks * g_passo, InpBetaTicks * g_passo, InpKTicks * g_passo));

   return true;
}

//+------------------------------------------------------------------+
void preencherParametrosSessao(osc_db_mm_p8_002_000_session_parameters &parameters){
   parameters.database_prefix = InpPrefixoAtivo;
   parameters.ea_version = MM_EA_VERSION;
   parameters.magic = InpMagic;
   parameters.lot = InpLote;
   parameters.max_position = InpPosMax;
   parameters.book_depth = InpTicksBook;
   parameters.lambda = InpLambda;
   parameters.alpha = InpAlpha;
   parameters.beta = InpBetaTicks;
   parameters.flow_decay = InpDecaiFluxo;
   parameters.inventory_k = InpKTicks;
   parameters.round_trip_cost = InpCustoRTMoeda;
   parameters.margin = InpMargemTicks;
   parameters.volatility_factor = InpFatorVolat;
   parameters.volatility_decay = InpDecaiVolat;
   parameters.requote_ticks = (int)InpReajusteTicks;
   parameters.interval_ms = InpIntervaloMs;
   parameters.max_spread_ticks = InpSpreadMaxTicks;
   parameters.start_time = InpInicio;
   parameters.end_time = InpFim;
   parameters.daily_loss_limit = InpPerdaDiaria;
   parameters.tarifa = InpTarifa;
   parameters.environment_delay_ms = InpPedagioAmbienteTesteMs;
   parameters.queue_penalty = InpPedagioFila;
   parameters.queue_penalty_unit = (int)MM_PENALTY_PER_CONTRACT;
   parameters.tick_multiplier = InpMultTick;
   parameters.ema_period = MM_EMA_PERIOD;
   parameters.atr_period = MM_ATR_PERIOD;
   parameters.trend_slope_bars = MM_EMA_SLOPE_BARS;
   parameters.trend_timeframe = EnumToString(PERIOD_M1);
}

//+------------------------------------------------------------------+
bool inicializarMemoriaVolatilidade(){
   g_capacidadeRetornosVolat = (int)MathCeil(30000.0 / InpIntervaloMs) + 16;
   if(ArrayResize(g_tempoRetornoVolat, g_capacidadeRetornosVolat) != g_capacidadeRetornosVolat)
      return false;
   if(ArrayResize(g_valorRetornoVolat, g_capacidadeRetornosVolat) != g_capacidadeRetornosVolat)
      return false;
   return true;
}

//+------------------------------------------------------------------+
void atualizarVolatilidadeRealizada(double mid, ulong agoraMs){
   while(g_inicioVolat1s < g_totalRetornosVolat
         && agoraMs - g_tempoRetornoVolat[(int)(g_inicioVolat1s % g_capacidadeRetornosVolat)] > 1000) {
      g_somaVolat1s -= g_valorRetornoVolat[(int)(g_inicioVolat1s % g_capacidadeRetornosVolat)];
      g_inicioVolat1s++;
   }
   while(g_inicioVolat5s < g_totalRetornosVolat
         && agoraMs - g_tempoRetornoVolat[(int)(g_inicioVolat5s % g_capacidadeRetornosVolat)] > 5000) {
      g_somaVolat5s -= g_valorRetornoVolat[(int)(g_inicioVolat5s % g_capacidadeRetornosVolat)];
      g_inicioVolat5s++;
   }
   while(g_inicioVolat30s < g_totalRetornosVolat
         && agoraMs - g_tempoRetornoVolat[(int)(g_inicioVolat30s % g_capacidadeRetornosVolat)] > 30000) {
      double retornoExpirado = g_valorRetornoVolat[(int)(g_inicioVolat30s % g_capacidadeRetornosVolat)];
      g_somaVolat30s -= retornoExpirado;
      g_inicioVolat30s++;
   }

   if(g_volatMidAnterior > 0) {
      double retorno = MathAbs(mid - g_volatMidAnterior);
      if(retorno > 0) {
         int indice = (int)(g_totalRetornosVolat % g_capacidadeRetornosVolat);
         g_tempoRetornoVolat[indice] = agoraMs;
         g_valorRetornoVolat[indice] = retorno;
         g_somaVolat1s += retorno;
         g_somaVolat5s += retorno;
         g_somaVolat30s += retorno;
         g_totalRetornosVolat++;
      }
   }
   g_volatMidAnterior = mid;
   g_sinais.volatility_1s = MathMax(0, g_somaVolat1s);
   g_sinais.volatility_5s = MathMax(0, g_somaVolat5s);
   g_sinais.volatility_30s = MathMax(0, g_somaVolat30s);
   g_sinais.volatility_observations = (int)(g_totalRetornosVolat - g_inicioVolat30s);
}

//+------------------------------------------------------------------+
void atualizarIndicadoresTendencia(ulong agoraMs){
   datetime barraAtual = iTime(_Symbol, PERIOD_M1, 0);
   if(barraAtual == g_ultimaBarraIndicador
      && g_sinais.indicators_available > 0)
      return;
   if(barraAtual == g_ultimaBarraIndicador
      && agoraMs - g_ultimaTentativaIndicadorMs < 1000)
      return;

   g_ultimaBarraIndicador = barraAtual;
   g_ultimaTentativaIndicadorMs = agoraMs;
   g_sinais.indicators_available = 0;
   if(g_atrHandle == INVALID_HANDLE || g_emaHandle == INVALID_HANDLE)
      return;

   double atr[1];
   double emaAtual[1];
   double emaAnterior[1];
   if(CopyBuffer(g_atrHandle, 0, 1, 1, atr) != 1) return;
   if(CopyBuffer(g_emaHandle, 0, 1, 1, emaAtual) != 1) return;
   if(CopyBuffer(g_emaHandle, 0, MM_EMA_SLOPE_BARS + 1, 1, emaAnterior) != 1) return;

   g_sinais.atr_m1 = atr[0];
   g_sinais.ema_m1 = emaAtual[0];
   g_sinais.ema_slope_m1 = emaAtual[0] - emaAnterior[0];
   g_sinais.trend_direction = g_sinais.ema_slope_m1 > 0 ? 1
                            : g_sinais.ema_slope_m1 < 0 ? -1 : 0;
   g_sinais.indicators_available = 1;
}

//+------------------------------------------------------------------+
int OnInit() {
   int resultadoValidacao = validarParametrosInicializacao();
   if(resultadoValidacao != INIT_SUCCEEDED) return resultadoValidacao;

   if(!inicializarMercado()) return INIT_FAILED;

   g_atrHandle = iATR(_Symbol, PERIOD_M1, MM_ATR_PERIOD);
   g_emaHandle = iMA(_Symbol, PERIOD_M1, MM_EMA_PERIOD, 0, MODE_EMA, PRICE_CLOSE);
   if(g_atrHandle == INVALID_HANDLE || g_emaHandle == INVALID_HANDLE)
      Print("Indicadores EMA/ATR indisponíveis; os sinais observacionais ficam sem dados até a recuperação");
   if(!inicializarMemoriaVolatilidade()) {
      Print("Falha ao alocar o histórico curto de volatilidade");
      EventKillTimer();
      MarketBookRelease(_Symbol);
      if(g_atrHandle != INVALID_HANDLE) IndicatorRelease(g_atrHandle);
      if(g_emaHandle != INVALID_HANDLE) IndicatorRelease(g_emaHandle);
      return INIT_FAILED;
   }
   ZeroMemory(g_saude);

   trade.SetExpertMagicNumber(InpMagic);
   trade.SetTypeFilling(ORDER_FILLING_RETURN); // padrão para ordens limite na B3
   g_minIni = minutosHM(InpInicio);
   g_minFim = minutosHM(InpFim);
   g_saldoDiario.Configurar(_Symbol, InpMagic, InpTarifa, InpPedagioFila);
   g_saldoDiario.CarregarInicial();
   osc_db_mm_p8_002_000_session_parameters parametrosSessao;
   preencherParametrosSessao(parametrosSessao);
   if(InpGravarSessaoBanco && !g_db.OpenP8Session(parametrosSessao)) {
      EventKillTimer();
      MarketBookRelease(_Symbol);
      if(g_atrHandle != INVALID_HANDLE) IndicatorRelease(g_atrHandle);
      if(g_emaHandle != INVALID_HANDLE) IndicatorRelease(g_emaHandle);
      return INIT_FAILED;
   }
   g_eaInicializado = true;
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason) {
   EventKillTimer();
   Comment("");
   if(g_eaInicializado) {
      cancelarTodas("desligamento");
      MarketBookRelease(_Symbol);
   }
   if(InpGravarSessaoBanco && g_db.SessionOpen())
      g_db.CloseP8Session(reason, g_saude, g_ultimoTickMsc);
   if(g_atrHandle != INVALID_HANDLE) {
      IndicatorRelease(g_atrHandle);
      g_atrHandle = INVALID_HANDLE;
   }
   if(g_emaHandle != INVALID_HANDLE) {
      IndicatorRelease(g_emaHandle);
      g_emaHandle = INVALID_HANDLE;
   }
}

//+------------------------------------------------------------------+
//| Estabelece a posição inicial sem processar negócios anteriores   |
//+------------------------------------------------------------------+
bool inicializarCursorTicks() {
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
void processarLoteTicks(MqlTick &ticks[],
                        int copiados,
                        long &ultimoMsc,
                        int &quantidadeUltimoMsc,
                        int &ignorados,
                        double &ewmaSinal,
                        double &ewmaVol){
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
      // if((ticks[i].flags & TICK_FLAG_BUY)  != 0) sinal =  1.0;
      // if((ticks[i].flags & TICK_FLAG_SELL) != 0) sinal = -1.0;
      bool buy = (ticks[i].flags & TICK_FLAG_BUY)  != 0;
      bool sell = (ticks[i].flags & TICK_FLAG_SELL) != 0;
      if (buy  && !sell) sinal =  1.0; else
      if (sell && !buy)  sinal = -1.0;

      if(sinal != 0 && ticks[i].volume > 0) {
         ewmaSinal = InpDecaiFluxo * ewmaSinal + sinal * (double)ticks[i].volume;
         ewmaVol   = InpDecaiFluxo * ewmaVol   +         (double)ticks[i].volume;
      }
   }
}

//+------------------------------------------------------------------+
//| Incorpora cada negócio uma única vez ao fluxo                    |
//+------------------------------------------------------------------+
bool atualizarFluxoTicks(){
   if(g_ultimoTickMsc < 0 && !inicializarCursorTicks()) return false;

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
      processarLoteTicks(ticks,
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
void processarEvento(bool reavaliacaoImediata = false) {
   if(!atualizarFluxoTicks()) {
      g_saude.tick_read_failures++;
      cancelarTodas("falha_leitura_ticks");
      aplicarRisco();
      return;
   }
   recalcular(reavaliacaoImediata);
}

//+------------------------------------------------------------------+
void atualizarDiaResumo() {
   g_saldoDiario.AtualizarDia();
}

//+------------------------------------------------------------------+
string formatarQuantidadeContratos(double quantidade){
   string texto = DoubleToString(quantidade, 8);
   int separadorDecimal = StringFind(texto, ".");
   if(separadorDecimal >= 0)   {
      while(StringLen(texto) > separadorDecimal + 1 &&
            StringSubstr(texto, StringLen(texto) - 1, 1) == "0")
         texto = StringSubstr(texto, 0, StringLen(texto) - 1);

      if(StringSubstr(texto, StringLen(texto) - 1, 1) == ".")
         texto = StringSubstr(texto, 0, StringLen(texto) - 1);
   }
   return texto;
}

//+------------------------------------------------------------------+
void atualizarPainelConta(){
   uint agoraMs = GetTickCount();
   if(g_ultimaAtualizacaoPainel > 0 && agoraMs - g_ultimaAtualizacaoPainel < 1000)
      return;
   g_ultimaAtualizacaoPainel = agoraMs;

   atualizarDiaResumo();

   string moeda = AccountInfoString(ACCOUNT_CURRENCY);
   string painel = "Conta: "
                  + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN))
                  + " - " + AccountInfoString(ACCOUNT_SERVER)
                  + "\nSímbolo: " + _Symbol + " _Point(" + DoubleToString(_Point, 5) + ")" + " Tick(" + DoubleToString(g_tick, 5) + ")"
                  + "\n--------------------"
                  + "\nInpFatorVolat: " + DoubleToString(InpFatorVolat, 2) + " | g_volat: " + DoubleToString(g_volat, 6)
                  + "\nSpread: " + DoubleToString(g_cotacao.spread, _Digits)
                  + " SpreadGrade: " + DoubleToString(g_cotacao.spreadGrade, _Digits)
                  + "\nFluxo: " + DoubleToString(g_cotacao.fluxo, 4)
                  + "\nDesequilíbrio: " + DoubleToString(g_cotacao.desequilibrio, 4)
                  + "\n--------------------"
                  + "\nQtd contratos no dia: ";
   if(g_saldoDiario.resumoIndisponivel()) {
      painel += "indisponível"
              + "\nProfit do dia (antes de tarifas e pedágios): indisponível"
              + "\nTarifas do dia: indisponível"
              + "\nPedágios do dia: indisponível"
              + "\nSaldo líquido das transações do dia: indisponível";
   } else {
      double tarifas = g_saldoDiario.Tarifas();
      double pedagios = g_saldoDiario.Pedagios();
      double saldoLiquido = g_saldoDiario.SaldoLiquido() - pedagios;
      double profitBruto = g_saldoDiario.SaldoLiquido() + tarifas;
      painel += formatarQuantidadeContratos(g_saldoDiario.quantidadeContratos())
              + "\nProfit do dia (antes de tarifas e pedágios): " + DoubleToString(profitBruto, 2) + " " + moeda
              + "\nTarifas do dia: " + DoubleToString(-tarifas, 2) + " " + moeda
              + "\nPedágios do dia: " + DoubleToString(-pedagios, 2) + " " + moeda
              + "\nSaldo líquido das transações do dia: "
              + DoubleToString(saldoLiquido, 2) + " " + moeda;
   }
   if(g_saldoDiario.Aviso() != "")
      painel += "\n" + g_saldoDiario.Aviso();

   painel += "\n--------------------"
           + "\nMargem disponível: "
           + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2) + " " + moeda
           + "\nMargem total (utilizada): "
           + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN), 2) + " " + moeda;
   Comment(painel);
}

//+------------------------------------------------------------------+
void gravarSaudeColetaSeNecessario(){
   if(g_db.WriteHealth(g_saude, g_ultimoTickMsc) > 0)
      ZeroMemory(g_saude);
}

//+------------------------------------------------------------------+
void OnTimer(){
   processarEvento();
   gravarSaudeColetaSeNecessario();
   atualizarPainelConta();
}

//+------------------------------------------------------------------+
//| Cada mudança no book                                             |
//+------------------------------------------------------------------+
void OnBookEvent(const string &simbolo){
   if(simbolo == _Symbol)
      processarEvento();
}

//+------------------------------------------------------------------+
void registrarEventoOrdem(const MqlTradeTransaction& trans,
                          const MqlTradeRequest& request,
                          const MqlTradeResult& result){
   g_saude.server_order_events += g_db.RegistrarTransacaoOrdem(trans, request, result);
}

//+------------------------------------------------------------------+
//| Registra execuções que alteram a posição líquida do símbolo      |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction& trans,
                        const MqlTradeRequest& request,
                        const MqlTradeResult& result){
   registrarEventoOrdem(trans, request, result);
   atualizarDiaResumo();
   if(trans.deal == 0) return;

   if(trans.type == TRADE_TRANSACTION_DEAL_DELETE){
      if(!g_saldoDiario.resumoIndisponivel())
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
      if(trans.symbol == _Symbol)
         processarEvento(true);
      return;
   }
   if(!g_saldoDiario.resumoIndisponivel())
      g_saldoDiario.AtualizarDealSelecionado(trans.deal);

   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) g_db.InsertSelectedDeal(trans.deal);
   if(trans.symbol == _Symbol)
      processarEvento(true);
}

//+------------------------------------------------------------------+
double resultadoDia(){
   double resultado = g_saldoDiario.ResultadoEa();
   if(PositionSelect(_Symbol))
      resultado += PositionGetDouble(POSITION_PROFIT) + InpTarifa + InpPedagioFila;
   return resultado;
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
double posLiquida() {
   if(!PositionSelect(_Symbol))
      return 0;
   double v = PositionGetDouble(POSITION_VOLUME);
   return (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? v : -v;
}

//+------------------------------------------------------------------+
void aguardarAntesDeEnviarOrdem(){
   if(InpPedagioAmbienteTesteMs > 0)
      Sleep(InpPedagioAmbienteTesteMs);
}

//+------------------------------------------------------------------+
void cancelarTodas(string motivo){
   for(int i = OrdersTotal() - 1; i >= 0; i--)   {
      ulong tk = OrderGetTicket(i);
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      double preco = OrderGetDouble(ORDER_PRICE_OPEN);
      double volume = OrderGetDouble(ORDER_VOLUME_CURRENT);
      long tipo = OrderGetInteger(ORDER_TYPE);
      aguardarAntesDeEnviarOrdem();
      retcodeTradeAceito(trade.OrderDelete(tk),
                         "cancelar ordens",
                         tk,
                         TRADE_RETCODE_DONE,
                         "CANCELAMENTO",
                         motivo,
                         tipo,
                         preco,
                         preco,
                         volume);
   }
}

//+------------------------------------------------------------------+
bool retcodeTradeAceito(bool resultado,
                        string operacao,
                        ulong ticket=0,
                        uint retcodeEsperado=TRADE_RETCODE_DONE,
                        string tipoEvento="SOLICITACAO_ORDEM",
                        string motivo="",
                        long tipoOrdem=-1,
                        double precoPedido=0,
                        double precoAnterior=0,
                        double volumePedido=0){
   uint retcode = trade.ResultRetcode();
   string descricao = trade.ResultRetcodeDescription();
   g_saude.order_requests++;
   g_db.InsertP8OrderEvent(tipoEvento,
                        motivo,
                        ticket > 0 ? ticket : trade.ResultOrder(),
                        trade.ResultDeal(),
                        -1,
                        InpMagic,
                        tipoOrdem,
                        -1,
                        precoPedido,
                        precoAnterior,
                        trade.ResultPrice(),
                        volumePedido,
                        -1,
                        trade.ResultVolume(),
                        retcode,
                        descricao);
   if(resultado && (retcode == TRADE_RETCODE_DONE
                    || retcode == TRADE_RETCODE_NO_CHANGES
                    || retcode == retcodeEsperado))
      return true;

   g_saude.order_request_failures++;
   Print("Operação não confirmada ao ", operacao,
         ticket > 0 ? " ordem " + IntegerToString((long)ticket) : "",
         ". Retcode ", retcode, ": ", descricao);
   return false;
}

//+------------------------------------------------------------------+
void zerarPosicao(string motivo){
   if(!PositionSelect(_Symbol))
      return;
   long tipoPosicao = PositionGetInteger(POSITION_TYPE);
   double preco = PositionGetDouble(POSITION_PRICE_OPEN);
   double volume = PositionGetDouble(POSITION_VOLUME);
   long tipoFechamento = tipoPosicao == POSITION_TYPE_BUY ? ORDER_TYPE_SELL : ORDER_TYPE_BUY;
   aguardarAntesDeEnviarOrdem();
   retcodeTradeAceito(trade.PositionClose(_Symbol),
                      "zerar posição",
                      0,
                      TRADE_RETCODE_DONE_PARTIAL,
                      "FECHAMENTO_POSICAO",
                      motivo,
                      tipoFechamento,
                      0,
                      preco,
                      volume);
}

//+------------------------------------------------------------------+
//| Aplica os limites de horário e de perda                           |
//+------------------------------------------------------------------+
bool aplicarRisco(){
   atualizarDiaResumo();
   MqlDateTime d;
   TimeToStruct(TimeCurrent(), d);
   int minutos = d.hour * 60 + d.min;

   if(g_parado && d.day_of_year != g_diaParado)
      g_parado = false;

   if(minutos >= g_minFim) {
      g_saude.risk_time_blocked++;
      cancelarTodas("fim_horario");
      zerarPosicao("fim_horario");
      return false;
   }
   if(minutos < g_minIni) {
      g_saude.risk_time_blocked++;
      cancelarTodas("antes_horario");
      return false;
   }
   if(g_parado) {
      g_saude.risk_daily_stop++;
      cancelarTodas("stop_diario");
      return false;
   }

   if(g_saldoDiario.resumoIndisponivel()) {
      g_saude.risk_summary_unavailable++;
      cancelarTodas("saldo_diario_indisponivel");
      return false;
   }

   if(resultadoDia() <= -InpPerdaDiaria) {
      g_parado    = true;
      g_diaParado = d.day_of_year;
      g_saude.risk_daily_stop++;
      cancelarTodas("limite_perda_diaria");
      zerarPosicao("limite_perda_diaria");
      Print("Stop diário acionado. Robô parado até amanhã.");
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Mantém UMA ordem limite do tipo pedido no preço desejado.        |
//| preco <= 0 significa "não quero ordem deste lado".               |
//+------------------------------------------------------------------+
void atualizarOrdem(ENUM_ORDER_TYPE tipo, double preco, double posicao, double volumeDesejado){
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
      double precoOrdem = OrderGetDouble(ORDER_PRICE_OPEN);
      if(ticket == 0) {
         ticket          = tk;
         precoAtual      = precoOrdem;
         volumePendente += volumeOrdem;
      } else {
         aguardarAntesDeEnviarOrdem();
         if(!retcodeTradeAceito(trade.OrderDelete(tk),
                                "cancelar ordem duplicada",
                                tk,
                                TRADE_RETCODE_DONE,
                                "CANCELAMENTO",
                                "ordem duplicada",
                                tipo,
                                precoOrdem,
                                precoOrdem,
                                volumeOrdem))
            volumePendente += volumeOrdem;
      }
   }

   if(preco <= 0 || volumeDesejado <= 0) {
      g_saude.disabled_quote_side++;
      if(ticket > 0) {
         aguardarAntesDeEnviarOrdem();
         retcodeTradeAceito(trade.OrderDelete(ticket),
                            "cancelar cotação",
                            ticket,
                            TRADE_RETCODE_DONE,
                            "CANCELAMENTO",
                            "preço do lado desativado",
                            tipo,
                            precoAtual,
                            precoAtual,
                            volumePendente);
      }
      return;
   }

   if(volumePendente > volumeDesejado + 1e-9) {
      g_saude.inventory_limit++;
      if(ticket > 0) {
         aguardarAntesDeEnviarOrdem();
         retcodeTradeAceito(trade.OrderDelete(ticket),
                            "cancelar ordem maior que volume redutor",
                            ticket,
                            TRADE_RETCODE_DONE,
                            "CANCELAMENTO",
                            "volume pendente excede a posição disponível",
                            tipo,
                            precoAtual,
                            precoAtual,
                            volumePendente);
      }
      return;
   }

   preco = NormalizeDouble(preco, _Digits);

   if(ticket == 0) {
      double exposicaoProjetada = tipo == ORDER_TYPE_BUY_LIMIT
                                  ? posicao + volumeDesejado
                                  : posicao - volumeDesejado;
      if(tipo == ORDER_TYPE_BUY_LIMIT && exposicaoProjetada > InpPosMax + 1e-9) {
         g_saude.inventory_limit++;
         return;
      }
      if(tipo == ORDER_TYPE_SELL_LIMIT && exposicaoProjetada < -InpPosMax - 1e-9) {
         g_saude.inventory_limit++;
         return;
      }

      if(tipo == ORDER_TYPE_BUY_LIMIT) {
         aguardarAntesDeEnviarOrdem();
         retcodeTradeAceito(trade.BuyLimit(volumeDesejado, preco, _Symbol, 0, 0, ORDER_TIME_DAY, 0, "MM"),
                            "enviar compra limitada",
                            0,
                            TRADE_RETCODE_PLACED,
                            "ENVIO_COMPRA",
                            "cotação por modelo",
                            tipo,
                            preco,
                            0,
                            volumeDesejado);
      } else {
         aguardarAntesDeEnviarOrdem();
         retcodeTradeAceito(trade.SellLimit(volumeDesejado, preco, _Symbol, 0, 0, ORDER_TIME_DAY, 0, "MM"),
                            "enviar venda limitada",
                            0,
                            TRADE_RETCODE_PLACED,
                            "ENVIO_VENDA",
                            "cotação por modelo",
                            tipo,
                            preco,
                            0,
                            volumeDesejado);
      }
   } else {
      double exposicaoProjetada = tipo == ORDER_TYPE_BUY_LIMIT
                                  ? posicao + volumePendente
                                  : posicao - volumePendente;
      if((tipo == ORDER_TYPE_BUY_LIMIT && exposicaoProjetada > InpPosMax + 1e-9)
         || (tipo == ORDER_TYPE_SELL_LIMIT && exposicaoProjetada < -InpPosMax - 1e-9)) {
         g_saude.inventory_limit++;
         aguardarAntesDeEnviarOrdem();
         retcodeTradeAceito(trade.OrderDelete(ticket),
                            "cancelar cotação por limite de posição",
                            ticket,
                            TRADE_RETCODE_DONE,
                            "CANCELAMENTO",
                            "limite de posição",
                            tipo,
                            precoAtual,
                            precoAtual,
                            volumePendente);
         return;
      }

      if(MathAbs(preco - precoAtual) >= InpReajusteTicks * g_passo - 1e-9) {
         aguardarAntesDeEnviarOrdem();
         retcodeTradeAceito(trade.OrderModify(ticket, preco, 0, 0, ORDER_TIME_DAY, 0),
                            "alterar cotação",
                            ticket,
                            TRADE_RETCODE_DONE,
                            "ALTERACAO",
                            "cotação recalculada",
                            tipo,
                            preco,
                            precoAtual,
                            volumePendente);
      }
   }
}

//+------------------------------------------------------------------+
// Varre o book de ofertas e descobre o melhor bid e melhor ask.
// Grava nas variáveis g_cotacao.melhorBid, g_cotacao.melhorAsk e g_cotacao.mid.
bool lerBook(MqlBookInfo &book[]) {
   if(!MarketBookGet(_Symbol, book))  return false;
   const int n = ArraySize(book);
   if(n == 0) return false;

   g_cotacao.melhorBid = 0;
   g_cotacao.melhorAsk = DBL_MAX;
   for(int i = 0; i < n; i++) {
      if(book[i].type == BOOK_TYPE_BUY ) g_cotacao.melhorBid = MathMax(g_cotacao.melhorBid, book[i].price); else
      if(book[i].type == BOOK_TYPE_SELL) g_cotacao.melhorAsk = MathMin(g_cotacao.melhorAsk, book[i].price);
   }

   g_cotacao.kBid = KBaixo(g_cotacao.melhorBid);
   g_cotacao.kAsk = KCima(g_cotacao.melhorAsk);           // balde do melhor ask

   g_cotacao.spreadGrade =  (g_cotacao.kAsk      - g_cotacao.kBid     ) * g_passo;
   g_cotacao.spread      =   g_cotacao.melhorAsk - g_cotacao.melhorBid;
   g_cotacao.mid         =  (g_cotacao.melhorAsk + g_cotacao.melhorBid) / 2.0;

   return g_cotacao.melhorBid   > 0
       && g_cotacao.melhorAsk  != DBL_MAX
       && g_cotacao.melhorAsk   > g_cotacao.melhorBid
       && g_cotacao.spread      > 0
       && g_cotacao.spreadGrade > 0;
}

//+------------------------------------------------------------------+
bool calcularProfundidade(MqlBookInfo &book[]) {
   const int n = ArraySize(book);

   if(g_cotacao.spreadGrade <= 0) return false;

   //--- força de compradores (qb) e vendedores (qa) no topo do book
   g_cotacao.qb = 0; g_cotacao.qa = 0;
   for(int i = 0; i < n; i++) {
      if(book[i].type == BOOK_TYPE_BUY) {

         double nivel = g_cotacao.kBid - KBaixo(book[i].price); // 0 = balde do topo
         if(nivel < InpTicksBook)
            g_cotacao.qb += MathExp(-InpLambda * nivel) * (double)book[i].volume;

      } else if(book[i].type == BOOK_TYPE_SELL) {

         double nivel = KCima(book[i].price) - g_cotacao.kAsk;
         if(nivel < InpTicksBook)
            g_cotacao.qa += MathExp(-InpLambda * nivel) * (double)book[i].volume;
      }
   }
   return g_cotacao.qb + g_cotacao.qa > 0;
}

//+------------------------------------------------------------------+
void calcularReserva() {
   //--- 1) microprice: meio do book empurrado para o lado mais forte
   g_cotacao.desequilibrio = (g_cotacao.qb - g_cotacao.qa) / (g_cotacao.qb + g_cotacao.qa);
   g_cotacao.micro = g_cotacao.mid + InpAlpha * g_cotacao.desequilibrio * g_cotacao.spreadGrade / 2.0;

   //--- 2) fluxo: quem agrediu mais nos últimos negócios
   g_cotacao.fluxo = (g_ewmaVol > 0) ? g_ewmaSinal / g_ewmaVol : 0;

   //--- 3) preço justo (Beta vem em ticks da grade; converte para preço)
   g_cotacao.justo = g_cotacao.micro + InpBetaTicks * g_cotacao.fluxo * g_passo;

   //--- 4) preço de reserva: desconta a posição que já tenho
   g_cotacao.posicao = posLiquida();
   g_cotacao.reserva = g_cotacao.justo - InpKTicks * g_cotacao.posicao * g_passo;
}

//+------------------------------------------------------------------+
//--- 5) volatilidade recente (média móvel do quanto o meio se mexe)
void atualizarVolatilidade(){
   if(g_midAnt > 0)
      g_volat = InpDecaiVolat * g_volat + (1.0 - InpDecaiVolat) * MathAbs(g_cotacao.mid - g_midAnt);
   g_midAnt = g_cotacao.mid;
}

//+------------------------------------------------------------------+
void calcularPrecosOrdens(){
   atualizarVolatilidade();

   //--- 6) meia-distância entre reserva e cada cotação
   // g_cotacao.delta = (InpCustoRT + InpMargem) / 2.0 + InpFatorVolat * g_volat;
   // g_cotacao.precoBid = paraBaixo(g_cotacao.reserva - g_cotacao.delta);
   // g_cotacao.precoAsk = paraCima(g_cotacao.reserva + g_cotacao.delta);

   //--- 6) meia-distância entre a reserva e cada cotação
   //    deltaBase: cobre custo + margem (vale para as duas ordens)
   //    deltaVolat : extra por volatilidade
   //    Ordem de ENTRADA = a que abre ou aumenta posição (leva deltaVolat)
   //    Ordem de SAÍDA   = a que reduz posição (só deltaBase, para sair mais rápido)
   double deltaBase   = (g_custoPts + InpMargemTicks * g_passo) / 2.0;
   double deltaVolat  = InpFatorVolat * g_volat;
   g_cotacao.delta = deltaBase + deltaVolat;

   double deltaBid = g_cotacao.delta;
   double deltaAsk = g_cotacao.delta;
   if(InpVolSoNaEntrada){
      if(g_cotacao.posicao < 0) deltaBid = deltaBase; else  // vendido: a compra é a saída
      if(g_cotacao.posicao > 0) deltaAsk = deltaBase;       // comprado: a venda é a saída
   }

   //--- nunca cruza o book real (ordem fica passiva) e arredonda para a grade
   g_cotacao.precoBid = ParaBaixo(MathMin(g_cotacao.reserva - deltaBid, g_cotacao.melhorAsk - g_tick));
   g_cotacao.precoAsk = ParaCima (MathMax(g_cotacao.reserva + deltaAsk, g_cotacao.melhorBid + g_tick));
   if(g_cotacao.precoAsk <= g_cotacao.precoBid)
      g_cotacao.precoAsk = ParaCima(g_cotacao.precoBid + g_passo);
}

//+------------------------------------------------------------------+
void afastarSaidaDoPrecoEntrada(){
   if(g_cotacao.posicao == 0 || !PositionSelect(_Symbol)){
      return;
   }

   double precoEntrada = PositionGetDouble(POSITION_PRICE_OPEN);
   if(precoEntrada <= 0 || g_tick <= 0){
      return;
   }

   if(g_cotacao.posicao > 0
      && NormalizeDouble(g_cotacao.precoAsk, _Digits) == NormalizeDouble(precoEntrada, _Digits)){
      g_cotacao.precoAsk = NormalizeDouble(g_cotacao.precoAsk + g_tick, _Digits);
   } else if(g_cotacao.posicao < 0
             && NormalizeDouble(g_cotacao.precoBid, _Digits) == NormalizeDouble(precoEntrada, _Digits)){
      g_cotacao.precoBid = NormalizeDouble(g_cotacao.precoBid - g_tick, _Digits);
   }
}

//+------------------------------------------------------------------+
//+------------------------------------------------------------------+
void atualizarOrdensPorInventario(){
   double volumeCompra = InpLote;
   double volumeVenda = InpLote;
   if(g_cotacao.posicao > 0)
      volumeVenda = MathMin(InpLote, g_cotacao.posicao);
   else if(g_cotacao.posicao < 0)
      volumeCompra = MathMin(InpLote, MathAbs(g_cotacao.posicao));

   atualizarOrdem(ORDER_TYPE_BUY_LIMIT,
                  g_cotacao.precoBid,
                  g_cotacao.posicao,
                  volumeCompra);
   atualizarOrdem(ORDER_TYPE_SELL_LIMIT,
                  g_cotacao.precoAsk,
                  g_cotacao.posicao,
                  volumeVenda);
}

//+------------------------------------------------------------------+
void atualizarOrdemRedutoraSpreadExcessivo(){
   g_cotacao.posicao = posLiquida();
   if(g_cotacao.posicao == 0) {
      cancelarTodas("spread_excessivo");
      return;
   }

   g_cotacao.precoBid = 0;
   g_cotacao.precoAsk = 0;
   if(g_cotacao.posicao > 0) g_cotacao.precoAsk = g_cotacao.melhorAsk;  else
                             g_cotacao.precoBid = g_cotacao.melhorBid;

   afastarSaidaDoPrecoEntrada();
   atualizarOrdensPorInventario();
}

//+------------------------------------------------------------------+
void registrarAmostraCotacao(){
   osc_db_mm_p8_002_000_sample sample;
   sample.bid = g_cotacao.melhorBid;
   sample.ask = g_cotacao.melhorAsk;
   sample.bid_depth = g_cotacao.qb;
   sample.ask_depth = g_cotacao.qa;
   sample.imbalance = g_cotacao.desequilibrio;
   sample.flow_signal_ewma = g_ewmaSinal;
   sample.flow_volume_ewma = g_ewmaVol;
   sample.flow_normalized = g_cotacao.fluxo;
   sample.mid = g_cotacao.mid;
   sample.microprice = g_cotacao.micro;
   sample.fair_price = g_cotacao.justo;
   sample.reserve_price = g_cotacao.reserva;
   sample.position = g_cotacao.posicao;
   sample.volatility = g_volat;
   sample.quote_delta = g_cotacao.delta;
   sample.quote_bid = g_cotacao.precoBid;
   sample.quote_ask = g_cotacao.precoAsk;
   if(g_db.InsertP8Sample(sample, g_sinais, TimeCurrent(), GetTickCount64()) > 0)
      g_saude.samples_written++;
}

//+------------------------------------------------------------------+
//| Coração do robô                                                  |
//+------------------------------------------------------------------+
void recalcular(bool reavaliacaoImediata = false){
   //--- limita a frequência (evita excesso de mensagens à bolsa)
   uint agora = GetTickCount();
   if(!reavaliacaoImediata && agora - g_ultimo < (uint)InpIntervaloMs) return;
   g_ultimo = agora;
   g_saude.cycles_processed++;

   if(!aplicarRisco()) return;

   MqlBookInfo book[];
   if(!lerBook(book)) {
      g_saude.invalid_book++;
      return;
   }
   const ulong agoraMs = GetTickCount64();
   g_db.UpdateBookContext(book, agoraMs);
   atualizarVolatilidadeRealizada(g_cotacao.mid, agoraMs);
   atualizarIndicadoresTendencia(agoraMs);

   if(g_cotacao.spread > InpSpreadMaxTicks * g_passo){
      g_saude.excessive_spread++;
      atualizarOrdemRedutoraSpreadExcessivo();
      return;
   }

   if(!calcularProfundidade(book)) {
      g_saude.invalid_depth++;
      return;
   }

   calcularReserva();
   calcularPrecosOrdens();
   afastarSaidaDoPrecoEntrada();
   registrarAmostraCotacao();
   g_saude.cycles_quoted++;
   atualizarOrdensPorInventario();
}
//+------------------------------------------------------------------+
