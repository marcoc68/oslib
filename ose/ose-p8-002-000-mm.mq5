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
//|                WIN   WDO   MES   MNQ                                      |
//| CustoRT        2.5   0.25  0.08  0.20  (ptos, ida e volta, sem corretagem)|
//| Margem         1.0   0.5   0.05  0.05  (quanto queremos ganhar)           |
//| Beta           5.0   0.5   0.10  0.10  (pontos por unidade de fluxo )     |
//| K              5.0   0.5   0.05  0.05  (pontos por volume na posicao)     |
//| DecaiFluxo     0.95  0.95  0.99  0.99 Mais negócios, mais memória         |
//| DecaiVolat     0.98  0,98  0,99  0,99 Mais negócios, mais memória         |
//| SpreadMaxTicks 4     4     3     3                                        |
//|                                                                           |
//|                                                                           |
//| 1 Tick         5.0   0.50                                                 |
//| 1 Pto          1.0   0.001                                                |
//| 1 Tick         5 Pt  0.5 Pt                                               |
//| 1 Tick(R$)     1,0    5,0                                                 |
//| 1 Pto(R$)      0,20  10,0                                                 |
//|                                                                           |
//|                                                                           |
//|                                                                           |
//+------------------------------------------------------------------+
#property copyright "Market Maker preco justo"
#property version   "1.04"
#property strict

#define MM_EA_VERSION "1.04"
#define MM_EMA_PERIOD 20
#define MM_ATR_PERIOD 14
#define MM_EMA_SLOPE_BARS 3
#define MM_HEALTH_INTERVAL_MS 1000

#include <Trade/Trade.mqh>
#include <oslib/osc/Log.mqh>
#include <oslib/osc/data/osc_db_mm.mqh>
#include <oslib/osc/osc_saldo_diario.mqh>

//--- Operação
CTrade trade;
osc_db_mm g_db;
input group "=== OPERACAO ==="
input double InpLote           = 1;        // Lote por ordem (contratos)
input double InpPosMax         = 1;        // Posição máxima comprada ou vendida
input long   InpMagic          = 20261026; // Número mágico (identifica as ordens do robô)

//--- PRECO JUSTO
input group "=== PRECO JUSTO ==="
input int    InpTicksBook      = 10;       // Profundidade do book lida (em ticks a partir do topo)
input double InpLambda         = 0.5;      // Lambda:Quão rápido o peso cai nos níveis distantes
input double InpAlpha          = 1.0;      // Alpha:Confiança no desequilíbrio do book (1 = padrão)
input double InpBeta           = 2.0;      // Beta:Pontos somados por unidade de fluxo
input double InpDecaiFluxo     = 0.95;     // DecaiFluxo: Memória do fluxo (0.95 = lembra ~20 negócios)
input double InpK              = 0.5;      // K:Pontos de deslocamento por contrato de posição

//--- COTACAO
input group "=== COTACAO ==="
input double InpCustoRT        = 2.4;      // CustoRT: Custo ida e volta em pontos (taxas + corretagem) (win=0,5 e wdo = 2.5)
input double InpMargem         = 1.0;      // Margem: Lucro mínimo desejado em pontos
input double InpFatorVolat     = 1.0;      // FatorVolat:Quanto afastar as cotações quando o mercado agita
input double InpDecaiVolat     = 0.98;     // DecaiVolat:Memória da volatilidade
input int    InpReajusteTicks  = 1;        // ReajusteTicks:Só mexe na ordem se o preço mudar este nº de ticks
input int    InpIntervaloMs    = 200;      // IntervaloMs:Intervalo mínimo entre recálculos (ms)
input int    InpSpreadMaxTicks = 3;        // SpreadMaxTicks:Se o spread passar disso, não cota
input double InpTamanhoTick    = 1;        // TamanhoTick:Multiplica o tamnho do tick original

enum ENUM_MM_QUEUE_PENALTY_UNIT
{
   MM_PENALTY_PER_CONTRACT = 1
};

input group "=== PREMISSAS DE ANALISE ==="
input double InpPedagioFila = 0.0; // Pedágio por contrato, deduzido do saldo do painel e gravado no SQLite
input double InpTarifa      = 2.4; // TARIFA: Custo adicional por contrato (ida e volta), na moeda da conta

input group "=== BANCO DE DADOS ==="
input bool InpGravarSessaoBanco = false; // Grava a sessão e os eventos no SQLite
input string InpPrefixoAtivo = ""; // Vazio usa os três primeiros caracteres do símbolo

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
long   g_ultimoSampleId = 0;
datetime g_ultimoSampleServerTime = 0;
ulong  g_ultimoSampleMonotonicMs = 0;
ulong  g_ultimoBookMonotonicMs = 0;
ulong  g_ultimoHealthMonotonicMs = 0;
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
string g_niveisBidBook = "";
string g_niveisAskBook = "";

#define LOTE_TICKS 2000
#define MAX_TICKS 65536
#define NIVEIS_BOOK_EVENTO 3

struct DadosCotacao{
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
int MinutosHM(string s){
   return (int)StringToInteger(StringSubstr(s, 0, 2)) * 60
        + (int)StringToInteger(StringSubstr(s, 3, 2));
}

//+------------------------------------------------------------------+
string prefixoArquivoBanco(){
   string prefixo = InpPrefixoAtivo;
   StringTrimLeft(prefixo);
   StringTrimRight(prefixo);
   if(prefixo != "")
      return prefixo;

   int tamanho = StringLen(_Symbol);
   if(tamanho > 3) tamanho = 3;
   return StringSubstr(_Symbol, 0, tamanho);
}

//+------------------------------------------------------------------+
bool prefixoBancoValido(string prefixo){
   for(int i = 0; i < StringLen(prefixo); i++) {
      int caractere = (int)StringGetCharacter(prefixo, i);
      if((caractere >= 48 && caractere <= 57)
         || (caractere >= 65 && caractere <= 90)
         || (caractere >= 97 && caractere <= 122)
         || caractere == 45 || caractere == 95)
         continue;
      return false;
   }
   return StringLen(prefixo) > 0;
}

//+------------------------------------------------------------------+
int ValidarParametrosInicializacao(){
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

   if(InpTakeProfitTicks < 0) {
      Print("Take profit em ticks de trabalho não pode ser negativo");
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

   if(InpGravarSessaoBanco && !prefixoBancoValido(prefixoArquivoBanco())) {
      Print("Prefixo do banco inválido; use somente letras, números, hífen ou sublinhado");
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
                   + "_" + prefixoArquivoBanco() + ".sqlite";
   osc_mm_session_metadata metadata;
   metadata.ea_version = MM_EA_VERSION;
   metadata.account_currency = AccountInfoString(ACCOUNT_CURRENCY);
   metadata.tarifa = InpTarifa;
   metadata.queue_penalty = InpPedagioFila;
   metadata.queue_penalty_unit = (int)MM_PENALTY_PER_CONTRACT;
   metadata.symbol_tick_size = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   metadata.work_tick_size = g_tick;
   metadata.tick_multiplier = InpTamanhoTick;
   metadata.tick_value = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   metadata.tick_value_profit = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_PROFIT);
   metadata.tick_value_loss = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
   metadata.contract_size = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);
   metadata.symbol_digits = _Digits;
   metadata.volume_min = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   metadata.volume_step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   metadata.volume_max = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   metadata.ema_period = MM_EMA_PERIOD;
   metadata.atr_period = MM_ATR_PERIOD;
   metadata.trend_slope_bars = MM_EMA_SLOPE_BARS;
   metadata.trend_timeframe = EnumToString(PERIOD_M1);
   metadata.terminal_build = TerminalInfoInteger(TERMINAL_BUILD);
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
                           InpPerdaDiaria,
                           metadata);
}

//+------------------------------------------------------------------+
bool InicializarMemoriaVolatilidade(){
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
void AtualizarIndicadoresTendencia(ulong agoraMs){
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
   int resultadoValidacao = ValidarParametrosInicializacao();
   if(resultadoValidacao != INIT_SUCCEEDED)
      return resultadoValidacao;

   if(!InicializarMercado())
      return INIT_FAILED;

   g_atrHandle = iATR(_Symbol, PERIOD_M1, MM_ATR_PERIOD);
   g_emaHandle = iMA(_Symbol, PERIOD_M1, MM_EMA_PERIOD, 0, MODE_EMA, PRICE_CLOSE);
   if(g_atrHandle == INVALID_HANDLE || g_emaHandle == INVALID_HANDLE)
      Print("Indicadores EMA/ATR indisponíveis; os sinais observacionais ficam sem dados até a recuperação");
   if(!InicializarMemoriaVolatilidade()) {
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
   g_minIni = MinutosHM(InpInicio);
   g_minFim = MinutosHM(InpFim);
   g_saldoDiario.Configurar(_Symbol, InpMagic, InpTarifa, InpPedagioFila);
   g_saldoDiario.CarregarInicial();
   if(InpGravarSessaoBanco && !AbrirSessaoColeta()) {
      EventKillTimer();
      MarketBookRelease(_Symbol);
      if(g_atrHandle != INVALID_HANDLE) IndicatorRelease(g_atrHandle);
      if(g_emaHandle != INVALID_HANDLE) IndicatorRelease(g_emaHandle);
      return INIT_FAILED;
   }
   AtualizarPainelConta();
   g_eaInicializado = true;
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason) {
   EventKillTimer();
   Comment("");
   if(g_eaInicializado) {
      CancelarTodas("desligamento");
      MarketBookRelease(_Symbol);
   }
   if(InpGravarSessaoBanco && g_db.SessionOpen()) {
      g_ultimoHealthMonotonicMs = 0;
      GravarSaudeColeta();
      g_db.CloseSession(reason);
   }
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
void ProcessarEvento(bool reavaliacaoImediata = false) {
   if(!AtualizarFluxoTicks()) {
      g_saude.tick_read_failures++;
      CancelarTodas("falha_leitura_ticks");
      AplicarRisco();
      return;
   }
   Recalcular(reavaliacaoImediata);
}

//+------------------------------------------------------------------+
void AtualizarDiaResumo() {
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
void AtualizarPainelConta(){
   uint agoraMs = GetTickCount();
   if(g_ultimaAtualizacaoPainel > 0 && agoraMs - g_ultimaAtualizacaoPainel < 1000)
      return;
   g_ultimaAtualizacaoPainel = agoraMs;

   AtualizarDiaResumo();

   string moeda = AccountInfoString(ACCOUNT_CURRENCY);
   string painel = "Conta: "
                  + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN))
                  + " - " + AccountInfoString(ACCOUNT_SERVER)
                  + "\nSímbolo: " + _Symbol + " _Point(" + DoubleToString(_Point, 5) + ")" + " Tick(" + DoubleToString(g_tick, 5) + ")"
                  + "\nInpFatorVolat: " + DoubleToString(InpFatorVolat, 2) + " | g_volat: " + DoubleToString(g_volat, 6)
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

   painel += "\nMargem disponível: "
           + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN_FREE), 2) + " " + moeda
           + "\nMargem total (utilizada): "
           + DoubleToString(AccountInfoDouble(ACCOUNT_MARGIN), 2) + " " + moeda;
   Comment(painel);
}

//+------------------------------------------------------------------+
string SerializarNiveisBook(MqlBookInfo &book[], long tipoLado){
   double precos[NIVEIS_BOOK_EVENTO];
   long volumes[NIVEIS_BOOK_EVENTO];
   ArrayInitialize(precos, 0.0);
   ArrayInitialize(volumes, 0);

   for(int i = 0; i < ArraySize(book); i++) {
      if((long)book[i].type != tipoLado)
         continue;

      int indiceExistente = -1;
      for(int nivel = 0; nivel < NIVEIS_BOOK_EVENTO; nivel++) {
         if(precos[nivel] == book[i].price) {
            indiceExistente = nivel;
            break;
         }
      }
      if(indiceExistente >= 0) {
         volumes[indiceExistente] += book[i].volume;
         continue;
      }

      for(int nivel = 0; nivel < NIVEIS_BOOK_EVENTO; nivel++) {
         if(precos[nivel] == 0
            || (tipoLado == BOOK_TYPE_BUY && book[i].price > precos[nivel])
            || (tipoLado == BOOK_TYPE_SELL && book[i].price < precos[nivel])) {
            for(int mover = NIVEIS_BOOK_EVENTO - 1; mover > nivel; mover--) {
               precos[mover] = precos[mover - 1];
               volumes[mover] = volumes[mover - 1];
            }
            precos[nivel] = book[i].price;
            volumes[nivel] = book[i].volume;
            break;
         }
      }
   }

   string niveis = "";
   for(int i = 0; i < NIVEIS_BOOK_EVENTO; i++) {
      if(precos[i] <= 0)
         continue;
      if(niveis != "")
         niveis += "|";
      niveis += DoubleToString(precos[i], _Digits) + ":" + IntegerToString(volumes[i]);
   }
   return niveis;
}

//+------------------------------------------------------------------+
void RegistrarEventoOrdem(string tipoEvento,
                           string motivo,
                           ulong ticketOrdem,
                           ulong ticketDeal,
                           long requestId,
                           long magic,
                           long tipoOrdem,
                           long estadoOrdem,
                           double precoPedido,
                           double precoAnterior,
                           double precoExecucao,
                           double volumePedido,
                           double volumeRestante,
                           double volumeExecutado,
                           long retcode,
                           string descricaoRetcode)
{
   if(!InpGravarSessaoBanco || !g_db.SessionOpen())
      return;

   ulong agoraMs = GetTickCount64();
   long idadeSinal = g_ultimoSampleId > 0
                     ? (long)(agoraMs - g_ultimoSampleMonotonicMs)
                     : -1;
   g_db.InsertOrderEvent(TimeCurrent(),
                         TimeLocal(),
                         agoraMs,
                         tipoEvento,
                         motivo,
                         ticketOrdem,
                         ticketDeal,
                         requestId,
                         _Symbol,
                         magic,
                         tipoOrdem,
                         estadoOrdem,
                         precoPedido,
                         precoAnterior,
                         precoExecucao,
                         volumePedido,
                         volumeRestante,
                         volumeExecutado,
                         retcode,
                         descricaoRetcode,
                         g_ultimoSampleId,
                         idadeSinal,
                         g_niveisBidBook,
                         g_niveisAskBook);
}

//+------------------------------------------------------------------+
void GravarSaudeColeta(){
   if(!InpGravarSessaoBanco || !g_db.SessionOpen())
      return;
   ulong agoraMs = GetTickCount64();
   if(g_ultimoHealthMonotonicMs > 0
      && agoraMs - g_ultimoHealthMonotonicMs < MM_HEALTH_INTERVAL_MS)
      return;
   g_ultimoHealthMonotonicMs = agoraMs;

   if(g_db.InsertHealth(TimeCurrent(),
                        TimeLocal(),
                        agoraMs,
                        g_saude,
                        g_ultimoSampleServerTime,
                        (long)g_ultimoSampleMonotonicMs,
                        (long)g_ultimoBookMonotonicMs,
                        g_ultimoTickMsc))
      ZeroMemory(g_saude);
}

//+------------------------------------------------------------------+
void OnTimer(){
   AtualizarPainelConta();
   ProcessarEvento();
   GravarSaudeColeta();
}

//+------------------------------------------------------------------+
//| Cada mudança no book                                             |
//+------------------------------------------------------------------+
void OnBookEvent(const string &simbolo){
   if(simbolo == _Symbol)
      ProcessarEvento();
}

//+------------------------------------------------------------------+
void RegistrarTransacaoOrdem(const MqlTradeTransaction &trans,
                              const MqlTradeRequest &request,
                              const MqlTradeResult &result){
   if(trans.type == TRADE_TRANSACTION_REQUEST) {
      if(request.symbol != _Symbol || (long)request.magic != InpMagic)
         return;
      g_saude.server_order_events++;
      RegistrarEventoOrdem("RESPOSTA_CORRETORA",
                           request.comment,
                           result.order > 0 ? result.order : request.order,
                           result.deal,
                           result.request_id,
                           (long)request.magic,
                           request.type,
                           -1,
                           request.price,
                           0,
                           result.price,
                           request.volume,
                           -1,
                           result.volume,
                           result.retcode,
                           result.comment);
      return;
   }

   if(trans.symbol != _Symbol || trans.order == 0)
      return;

   if(trans.type != TRADE_TRANSACTION_ORDER_ADD
      && trans.type != TRADE_TRANSACTION_ORDER_UPDATE
      && trans.type != TRADE_TRANSACTION_ORDER_DELETE
      && trans.type != TRADE_TRANSACTION_HISTORY_ADD
      && trans.type != TRADE_TRANSACTION_HISTORY_UPDATE
      && trans.type != TRADE_TRANSACTION_HISTORY_DELETE)
      return;

   long magic = -1;
   if(OrderSelect(trans.order))
      magic = OrderGetInteger(ORDER_MAGIC);
   else if(HistoryOrderSelect(trans.order))
      magic = HistoryOrderGetInteger(trans.order, ORDER_MAGIC);
   if(magic != InpMagic)
      return;

   string tipoEvento = "EVENTO_ORDEM_SERVIDOR";
   if(trans.type == TRADE_TRANSACTION_ORDER_ADD || trans.type == TRADE_TRANSACTION_HISTORY_ADD)
      tipoEvento = "ORDEM_ADICIONADA_SERVIDOR";
   if(trans.type == TRADE_TRANSACTION_ORDER_UPDATE || trans.type == TRADE_TRANSACTION_HISTORY_UPDATE)
      tipoEvento = "ORDEM_ATUALIZADA_SERVIDOR";
   if(trans.type == TRADE_TRANSACTION_ORDER_DELETE || trans.type == TRADE_TRANSACTION_HISTORY_DELETE)
      tipoEvento = "ORDEM_REMOVIDA_SERVIDOR";

   g_saude.server_order_events++;
   RegistrarEventoOrdem(tipoEvento,
                        "estado do servidor",
                        trans.order,
                        0,
                        -1,
                        magic,
                        trans.order_type,
                        trans.order_state,
                        trans.price,
                        0,
                        0,
                        trans.volume,
                        -1,
                        0,
                        0,
                        "");
}

//+------------------------------------------------------------------+
//| Registra execuções que alteram a posição líquida do símbolo      |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction& trans,
                        const MqlTradeRequest& request,
                        const MqlTradeResult& result){
   RegistrarTransacaoOrdem(trans, request, result);
   AtualizarDiaResumo();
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
      AtualizarPainelConta();
      if(trans.symbol == _Symbol)
         ProcessarEvento(true);
      return;
   }
   if(!g_saldoDiario.resumoIndisponivel())
      g_saldoDiario.AtualizarDealSelecionado(trans.deal);

   if(trans.type == TRADE_TRANSACTION_DEAL_ADD) RegistrarDeal(trans.deal);
   if(trans.symbol == _Symbol)
      ProcessarEvento(true);
}

//+------------------------------------------------------------------+
void RegistrarDeal(ulong deal){
   if(!InpGravarSessaoBanco || !g_db.SessionOpen())
      return;

   string symbol = HistoryDealGetString(deal, DEAL_SYMBOL);
   if(symbol != _Symbol)
      return;

   long dealMagic = HistoryDealGetInteger(deal, DEAL_MAGIC);
   long dealType = HistoryDealGetInteger(deal, DEAL_TYPE);
   double volume = HistoryDealGetDouble(deal, DEAL_VOLUME);
   double pedagio = dealMagic == InpMagic
                    && (dealType == DEAL_TYPE_BUY || dealType == DEAL_TYPE_SELL)
                    ? -InpPedagioFila * volume / 2.0
                    : 0;
   double tarifaManual = -g_saldoDiario.TarifaAdicionalDeal(dealType, volume);
   ulong agoraMs = GetTickCount64();
   long idadeSinal = g_ultimoSampleId > 0
                     ? (long)(agoraMs - g_ultimoSampleMonotonicMs)
                     : -1;
   g_db.InsertDeal(agoraMs,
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
                   HistoryDealGetDouble(deal, DEAL_FEE),
                   pedagio,
                   tarifaManual,
                   dealMagic == InpMagic ? 1 : 0,
                   g_ultimoSampleId,
                   idadeSinal);
   RegistrarEventoOrdem("FILL",
                        IntegerToString(HistoryDealGetInteger(deal, DEAL_REASON)),
                        (ulong)HistoryDealGetInteger(deal, DEAL_ORDER),
                        deal,
                        -1,
                        dealMagic,
                        dealType,
                        HistoryDealGetInteger(deal, DEAL_ENTRY),
                        0,
                        0,
                        HistoryDealGetDouble(deal, DEAL_PRICE),
                        volume,
                        -1,
                        volume,
                        0,
                        "deal executado");
}

//+------------------------------------------------------------------+
double ResultadoDia(){
   double resultado = g_saldoDiario.ResultadoEa();
   if(PositionSelect(_Symbol))
      resultado += PositionGetDouble(POSITION_PROFIT) + InpTarifa + InpPedagioFila;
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
void CancelarTodas(string motivo){
   for(int i = OrdersTotal() - 1; i >= 0; i--)   {
      ulong tk = OrderGetTicket(i);
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      double preco = OrderGetDouble(ORDER_PRICE_OPEN);
      double volume = OrderGetDouble(ORDER_VOLUME_CURRENT);
      long tipo = OrderGetInteger(ORDER_TYPE);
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
   RegistrarEventoOrdem(tipoEvento,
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
void ZerarPosicao(string motivo){
   if(!PositionSelect(_Symbol))
      return;
   long tipoPosicao = PositionGetInteger(POSITION_TYPE);
   double preco = PositionGetDouble(POSITION_PRICE_OPEN);
   double volume = PositionGetDouble(POSITION_VOLUME);
   long tipoFechamento = tipoPosicao == POSITION_TYPE_BUY ? ORDER_TYPE_SELL : ORDER_TYPE_BUY;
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
bool AplicarRisco(){
   AtualizarDiaResumo();
   MqlDateTime d;
   TimeToStruct(TimeCurrent(), d);
   int minutos = d.hour * 60 + d.min;

   if(g_parado && d.day_of_year != g_diaParado)
      g_parado = false;

   if(minutos >= g_minFim) {
      g_saude.risk_time_blocked++;
      CancelarTodas("fim_horario");
      ZerarPosicao("fim_horario");
      return false;
   }
   if(minutos < g_minIni) {
      g_saude.risk_time_blocked++;
      CancelarTodas("antes_horario");
      return false;
   }
   if(g_parado) {
      g_saude.risk_daily_stop++;
      CancelarTodas("stop_diario");
      return false;
   }

   if(g_saldoDiario.resumoIndisponivel()) {
      g_saude.risk_summary_unavailable++;
      CancelarTodas("saldo_diario_indisponivel");
      return false;
   }

   if(ResultadoDia() <= -InpPerdaDiaria) {
      g_parado    = true;
      g_diaParado = d.day_of_year;
      g_saude.risk_daily_stop++;
      CancelarTodas("limite_perda_diaria");
      ZerarPosicao("limite_perda_diaria");
      Print("Stop diário acionado. Robô parado até amanhã.");
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| Mantém UMA ordem limite do tipo pedido no preço desejado.        |
//| preco <= 0 significa "não quero ordem deste lado".               |
//+------------------------------------------------------------------+
void AtualizarOrdem(ENUM_ORDER_TYPE tipo, double preco, double posicao, double volumeDesejado){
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
      } else if(!retcodeTradeAceito(trade.OrderDelete(tk),
                                    "cancelar ordem duplicada",
                                    tk,
                                    TRADE_RETCODE_DONE,
                                    "CANCELAMENTO",
                                    "ordem duplicada",
                                    tipo,
                                    precoOrdem,
                                    precoOrdem,
                                    volumeOrdem)) {
         volumePendente += volumeOrdem;
      }
   }

   if(preco <= 0 || volumeDesejado <= 0) {
      g_saude.disabled_quote_side++;
      if(ticket > 0)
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
      return;
   }

   if(volumePendente > volumeDesejado + 1e-9) {
      g_saude.inventory_limit++;
      if(ticket > 0)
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

      if(tipo == ORDER_TYPE_BUY_LIMIT)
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
      else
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
   } else {
      double exposicaoProjetada = tipo == ORDER_TYPE_BUY_LIMIT
                                  ? posicao + volumePendente
                                  : posicao - volumePendente;
      if((tipo == ORDER_TYPE_BUY_LIMIT && exposicaoProjetada > InpPosMax + 1e-9)
         || (tipo == ORDER_TYPE_SELL_LIMIT && exposicaoProjetada < -InpPosMax - 1e-9)) {
         g_saude.inventory_limit++;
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

      if(MathAbs(preco - precoAtual) >= InpReajusteTicks * g_tick - 1e-9)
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
void afastarSaidaDoPrecoEntrada(DadosCotacao &cotacao){
   if(cotacao.posicao == 0 || !PositionSelect(_Symbol)){
      return;
   }

   double precoEntrada = PositionGetDouble(POSITION_PRICE_OPEN);
   if(precoEntrada <= 0 || g_tick <= 0){
      return;
   }

   if(cotacao.posicao > 0
      && NormalizeDouble(cotacao.precoAsk, _Digits) == NormalizeDouble(precoEntrada, _Digits)){
      cotacao.precoAsk = NormalizeDouble(cotacao.precoAsk + g_tick, _Digits);
   } else if(cotacao.posicao < 0
             && NormalizeDouble(cotacao.precoBid, _Digits) == NormalizeDouble(precoEntrada, _Digits)){
      cotacao.precoBid = NormalizeDouble(cotacao.precoBid - g_tick, _Digits);
   }
}

//+------------------------------------------------------------------+
long RegistrarAmostra(DadosCotacao &cotacao){
   if(!InpGravarSessaoBanco || !g_db.SessionOpen())
      return 0;

   ulong agoraMs = GetTickCount64();
   datetime horarioServidor = TimeCurrent();
   long sampleId = g_db.InsertSample(horarioServidor,
                     agoraMs,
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
                     cotacao.precoAsk,
                     g_sinais);
   if(sampleId > 0) {
      g_ultimoSampleId = sampleId;
      g_ultimoSampleServerTime = horarioServidor;
      g_ultimoSampleMonotonicMs = agoraMs;
   }
   return sampleId;
}

//+------------------------------------------------------------------+
void AtualizarOrdensPorInventario(DadosCotacao &cotacao){
   double volumeCompra = InpLote;
   double volumeVenda = InpLote;
   if(cotacao.posicao > 0)
      volumeVenda = MathMin(InpLote, cotacao.posicao);
   else if(cotacao.posicao < 0)
      volumeCompra = MathMin(InpLote, MathAbs(cotacao.posicao));

   AtualizarOrdem(ORDER_TYPE_BUY_LIMIT,
                  cotacao.precoBid,
                  cotacao.posicao,
                  volumeCompra);
   AtualizarOrdem(ORDER_TYPE_SELL_LIMIT,
                  cotacao.precoAsk,
                  cotacao.posicao,
                  volumeVenda);
}

//+------------------------------------------------------------------+
void AtualizarOrdemRedutoraSpreadExcessivo(DadosCotacao &cotacao){
   cotacao.posicao = PosLiquida();
   if(cotacao.posicao == 0) {
      CancelarTodas("spread_excessivo");
      return;
   }

   cotacao.precoBid = 0;
   cotacao.precoAsk = 0;
   if(cotacao.posicao > 0)
      cotacao.precoAsk = cotacao.melhorAsk;
   else
      cotacao.precoBid = cotacao.melhorBid;

   afastarSaidaDoPrecoEntrada(cotacao);
   AtualizarOrdensPorInventario(cotacao);
}

//+------------------------------------------------------------------+
//| Coração do robô                                                  |
//+------------------------------------------------------------------+
void Recalcular(bool reavaliacaoImediata = false){
   //--- limita a frequência (evita excesso de mensagens à bolsa)
   uint agora = GetTickCount();
   if(!reavaliacaoImediata && agora - g_ultimo < (uint)InpIntervaloMs) return;
   g_ultimo = agora;
   g_saude.cycles_processed++;

   if(!AplicarRisco()) return;

   MqlBookInfo book[];
   DadosCotacao cotacao;
   if(!LerBook(cotacao, book)) {
      g_saude.invalid_book++;
      return;
   }

   ulong agoraMs = GetTickCount64();
   g_ultimoBookMonotonicMs = agoraMs;
   g_niveisBidBook = SerializarNiveisBook(book, BOOK_TYPE_BUY);
   g_niveisAskBook = SerializarNiveisBook(book, BOOK_TYPE_SELL);
   atualizarVolatilidadeRealizada((cotacao.melhorBid + cotacao.melhorAsk) / 2.0, agoraMs);
   AtualizarIndicadoresTendencia(agoraMs);

   if(cotacao.melhorAsk - cotacao.melhorBid > InpSpreadMaxTicks * g_tick){
      g_saude.excessive_spread++;
      AtualizarOrdemRedutoraSpreadExcessivo(cotacao);
      return;
   }

   if(!CalcularProfundidade(book, cotacao)) {
      g_saude.invalid_depth++;
      return;
   }

   CalcularSinais(cotacao);
   CalcularPrecosOrdens(cotacao);
   AplicarLimiteTakeProfit(cotacao);
   afastarSaidaDoPrecoEntrada(cotacao);
   if(RegistrarAmostra(cotacao) > 0)
      g_saude.samples_written++;
   g_saude.cycles_quoted++;
   AtualizarOrdensPorInventario(cotacao);
}
//+------------------------------------------------------------------+
