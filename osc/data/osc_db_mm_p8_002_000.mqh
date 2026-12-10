//+------------------------------------------------------------------+
//|                                      osc_db_mm_p8_002_000.mqh    |
//+------------------------------------------------------------------+
#ifndef OSC_DB_MM_P8_002_000_MQH
#define OSC_DB_MM_P8_002_000_MQH

#include <oslib/osc/data/osc_db_mm.mqh>

#define OSC_DB_MM_P8_002_000_BOOK_LEVELS 3
#define OSC_DB_MM_P8_002_000_HEALTH_INTERVAL_MS 1000

struct osc_db_mm_p8_002_000_session_parameters{
   string database_prefix;
   string ea_version;
   long magic;
   double lot;
   double max_position;
   int book_depth;
   double lambda;
   double alpha;
   double beta;
   double flow_decay;
   double inventory_k;
   double round_trip_cost;
   double margin;
   double volatility_factor;
   double volatility_decay;
   int requote_ticks;
   int interval_ms;
   int max_spread_ticks;
   string start_time;
   string end_time;
   double daily_loss_limit;
   double tarifa;
   double queue_penalty;
   int queue_penalty_unit;
   int environment_delay_ms;
   double tick_multiplier;
   int ema_period;
   int atr_period;
   int trend_slope_bars;
   string trend_timeframe;
};

struct osc_db_mm_p8_002_000_sample{
   double bid;
   double ask;
   double bid_depth;
   double ask_depth;
   double imbalance;
   double flow_signal_ewma;
   double flow_volume_ewma;
   double flow_normalized;
   double mid;
   double microprice;
   double fair_price;
   double reserve_price;
   double position;
   double volatility;
   double quote_delta;
   double quote_bid;
   double quote_ask;
};

class osc_db_mm_p8_002_000: public osc_db_mm{
private:
   string m_symbol;
   long m_magic;
   double m_tarifa;
   double m_queue_penalty;
   long m_last_sample_id;
   datetime m_last_sample_server_time;
   ulong m_last_sample_monotonic_ms;
   ulong m_last_book_monotonic_ms;
   ulong m_last_health_monotonic_ms;
   string m_bid_book_levels;
   string m_ask_book_levels;

   string ResolvedPrefix(string prefix, string symbol){
      StringTrimLeft(prefix);
      StringTrimRight(prefix);
      if(prefix != "")
         return prefix;

      int length = StringLen(symbol);
      if(length > 3)
         length = 3;
      return StringSubstr(symbol, 0, length);
   }

   bool IsValidPrefix(string prefix, string symbol){
      prefix = ResolvedPrefix(prefix, symbol);
      for(int i = 0; i < StringLen(prefix); i++) {
         int character = (int)StringGetCharacter(prefix, i);
         if((character >= 48 && character <= 57)
            || (character >= 65 && character <= 90)
            || (character >= 97 && character <= 122)
            || character == 45 || character == 95)
            continue;
         return false;
      }
      return StringLen(prefix) > 0;
   }

   string SerializeBookLevels(MqlBookInfo &book[], long side){
      double prices[OSC_DB_MM_P8_002_000_BOOK_LEVELS];
      long volumes[OSC_DB_MM_P8_002_000_BOOK_LEVELS];
      ArrayInitialize(prices, 0.0);
      ArrayInitialize(volumes, 0);

      for(int i = 0; i < ArraySize(book); i++) {
         if((long)book[i].type != side)
            continue;

         int existing = -1;
         for(int level = 0; level < OSC_DB_MM_P8_002_000_BOOK_LEVELS; level++) {
            if(prices[level] == book[i].price) {
               existing = level;
               break;
            }
         }
         if(existing >= 0) {
            volumes[existing] += book[i].volume;
            continue;
         }

         for(int level = 0; level < OSC_DB_MM_P8_002_000_BOOK_LEVELS; level++) {
            if(prices[level] == 0
               || (side == BOOK_TYPE_BUY && book[i].price > prices[level])
               || (side == BOOK_TYPE_SELL && book[i].price < prices[level])) {
               for(int move = OSC_DB_MM_P8_002_000_BOOK_LEVELS - 1; move > level; move--) {
                  prices[move] = prices[move - 1];
                  volumes[move] = volumes[move - 1];
               }
               prices[level] = book[i].price;
               volumes[level] = book[i].volume;
               break;
            }
         }
      }

      string levels = "";
      for(int i = 0; i < OSC_DB_MM_P8_002_000_BOOK_LEVELS; i++) {
         if(prices[i] <= 0)
            continue;
         if(levels != "")
            levels += "|";
         levels += DoubleToString(prices[i], _Digits) + ":" + IntegerToString(volumes[i]);
      }
      return levels;
   }

public:
   bool DatabasePrefixValid(string prefix, string symbol){
      return IsValidPrefix(prefix, symbol);
   }

   bool OpenP8Session(const osc_db_mm_p8_002_000_session_parameters &parameters){
      string prefix = ResolvedPrefix(parameters.database_prefix, _Symbol);
      if(!IsValidPrefix(prefix, _Symbol)) {
         Print("Prefixo do banco inválido; use somente letras, números, hífen ou sublinhado");
         return false;
      }

      string database_name = "ose_mm_"
                           + IntegerToString((long)AccountInfoInteger(ACCOUNT_LOGIN))
                           + "_" + prefix + ".sqlite";
      osc_mm_session_metadata metadata;
      metadata.ea_version = parameters.ea_version;
      metadata.account_currency = AccountInfoString(ACCOUNT_CURRENCY);
      metadata.tarifa = parameters.tarifa;
      metadata.queue_penalty = parameters.queue_penalty;
      metadata.queue_penalty_unit = parameters.queue_penalty_unit;
      metadata.environment_delay_ms = parameters.environment_delay_ms;
      metadata.symbol_tick_size = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      metadata.work_tick_size = metadata.symbol_tick_size * parameters.tick_multiplier;
      metadata.tick_multiplier = parameters.tick_multiplier;
      metadata.tick_value = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      metadata.tick_value_profit = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_PROFIT);
      metadata.tick_value_loss = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
      metadata.contract_size = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);
      metadata.symbol_digits = _Digits;
      metadata.volume_min = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      metadata.volume_step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      metadata.volume_max = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
      metadata.ema_period = parameters.ema_period;
      metadata.atr_period = parameters.atr_period;
      metadata.trend_slope_bars = parameters.trend_slope_bars;
      metadata.trend_timeframe = parameters.trend_timeframe;
      metadata.terminal_build = TerminalInfoInteger(TERMINAL_BUILD);

      if(!OpenSession(database_name,
                      _Symbol,
                      AccountInfoString(ACCOUNT_SERVER),
                      (long)AccountInfoInteger(ACCOUNT_LOGIN),
                      EnumToString((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)),
                      parameters.magic,
                      parameters.lot,
                      parameters.max_position,
                      parameters.book_depth,
                      parameters.lambda,
                      parameters.alpha,
                      parameters.beta,
                      parameters.flow_decay,
                      parameters.inventory_k,
                      parameters.round_trip_cost,
                      parameters.margin,
                      parameters.volatility_factor,
                      parameters.volatility_decay,
                      parameters.requote_ticks,
                      parameters.interval_ms,
                      parameters.max_spread_ticks,
                      parameters.start_time,
                      parameters.end_time,
                      parameters.daily_loss_limit,
                      metadata))
         return false;

      m_symbol = _Symbol;
      m_magic = parameters.magic;
      m_tarifa = parameters.tarifa;
      m_queue_penalty = parameters.queue_penalty;
      m_last_sample_id = 0;
      m_last_sample_server_time = 0;
      m_last_sample_monotonic_ms = 0;
      m_last_book_monotonic_ms = 0;
      m_last_health_monotonic_ms = 0;
      m_bid_book_levels = "";
      m_ask_book_levels = "";
      return true;
   }

   long InsertP8Sample(const osc_db_mm_p8_002_000_sample &sample,
                       const osc_mm_sample_signals &signals,
                       datetime server_time,
                       ulong receive_monotonic_ms){
      if(!SessionOpen())
         return 0;

      long sample_id = InsertSample(server_time,
                                    receive_monotonic_ms,
                                    sample.bid,
                                    sample.ask,
                                    sample.bid_depth,
                                    sample.ask_depth,
                                    sample.imbalance,
                                    sample.flow_signal_ewma,
                                    sample.flow_volume_ewma,
                                    sample.flow_normalized,
                                    sample.mid,
                                    sample.microprice,
                                    sample.fair_price,
                                    sample.reserve_price,
                                    sample.position,
                                    sample.volatility,
                                    sample.quote_delta,
                                    sample.quote_bid,
                                    sample.quote_ask,
                                    signals);
      if(sample_id > 0) {
         m_last_sample_id = sample_id;
         m_last_sample_server_time = server_time;
         m_last_sample_monotonic_ms = receive_monotonic_ms;
      }
      return sample_id;
   }

   void UpdateBookContext(MqlBookInfo &book[], ulong monotonic_ms){
      if(!SessionOpen())
         return;
      m_last_book_monotonic_ms = monotonic_ms;
      m_bid_book_levels = SerializeBookLevels(book, BOOK_TYPE_BUY);
      m_ask_book_levels = SerializeBookLevels(book, BOOK_TYPE_SELL);
   }

   int RegistrarTransacaoOrdem(const MqlTradeTransaction &trans,
                               const MqlTradeRequest &request,
                               const MqlTradeResult &result){
      if(!SessionOpen())
         return 0;

      if(trans.type == TRADE_TRANSACTION_REQUEST) {
         if(request.symbol != m_symbol || (long)request.magic != m_magic)
            return 0;
         InsertP8OrderEvent("RESPOSTA_CORRETORA",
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
         return 1;
      }

      if(trans.symbol != m_symbol || trans.order == 0)
         return 0;

      if(trans.type != TRADE_TRANSACTION_ORDER_ADD
         && trans.type != TRADE_TRANSACTION_ORDER_UPDATE
         && trans.type != TRADE_TRANSACTION_ORDER_DELETE
         && trans.type != TRADE_TRANSACTION_HISTORY_ADD
         && trans.type != TRADE_TRANSACTION_HISTORY_UPDATE
         && trans.type != TRADE_TRANSACTION_HISTORY_DELETE)
         return 0;

      long magic = -1;
      if(OrderSelect(trans.order))
         magic = OrderGetInteger(ORDER_MAGIC);
      else if(HistoryOrderSelect(trans.order))
         magic = HistoryOrderGetInteger(trans.order, ORDER_MAGIC);
      if(magic != m_magic)
         return 0;

      string event_type = "EVENTO_ORDEM_SERVIDOR";
      if(trans.type == TRADE_TRANSACTION_ORDER_ADD || trans.type == TRADE_TRANSACTION_HISTORY_ADD)
         event_type = "ORDEM_ADICIONADA_SERVIDOR";
      if(trans.type == TRADE_TRANSACTION_ORDER_UPDATE || trans.type == TRADE_TRANSACTION_HISTORY_UPDATE)
         event_type = "ORDEM_ATUALIZADA_SERVIDOR";
      if(trans.type == TRADE_TRANSACTION_ORDER_DELETE || trans.type == TRADE_TRANSACTION_HISTORY_DELETE)
         event_type = "ORDEM_REMOVIDA_SERVIDOR";

      InsertP8OrderEvent(event_type,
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
      return 1;
   }

   bool InsertP8OrderEvent(string event_type,
                           string reason,
                           ulong order_ticket,
                           ulong deal_ticket,
                           long request_id,
                           long magic,
                           long order_type,
                           long order_state,
                           double requested_price,
                           double previous_price,
                           double execution_price,
                           double requested_volume,
                           double remaining_volume,
                           double execution_volume,
                           long retcode,
                           string retcode_description){
      if(!SessionOpen())
         return false;

      ulong now_ms = GetTickCount64();
      long signal_age_ms = m_last_sample_id > 0
                           ? (long)(now_ms - m_last_sample_monotonic_ms)
                           : -1;
      return InsertOrderEvent(TimeCurrent(),
                              TimeLocal(),
                              now_ms,
                              event_type,
                              reason,
                              order_ticket,
                              deal_ticket,
                              request_id,
                              m_symbol,
                              magic,
                              order_type,
                              order_state,
                              requested_price,
                              previous_price,
                              execution_price,
                              requested_volume,
                              remaining_volume,
                              execution_volume,
                              retcode,
                              retcode_description,
                              m_last_sample_id,
                              signal_age_ms,
                              m_bid_book_levels,
                              m_ask_book_levels);
   }

   bool InsertSelectedDeal(ulong deal){
      if(!SessionOpen())
         return false;

      string symbol = HistoryDealGetString(deal, DEAL_SYMBOL);
      if(symbol != m_symbol)
         return false;

      long deal_magic = HistoryDealGetInteger(deal, DEAL_MAGIC);
      long deal_type = HistoryDealGetInteger(deal, DEAL_TYPE);
      double volume = HistoryDealGetDouble(deal, DEAL_VOLUME);
      double queue_penalty = deal_magic == m_magic
                             && (deal_type == DEAL_TYPE_BUY || deal_type == DEAL_TYPE_SELL)
                             ? -m_queue_penalty * volume / 2.0
                             : 0;
      double manual_tarifa = (deal_type == DEAL_TYPE_BUY || deal_type == DEAL_TYPE_SELL)
                             ? -m_tarifa * volume / 2.0
                             : 0;
      ulong now_ms = GetTickCount64();
      long signal_age_ms = m_last_sample_id > 0
                           ? (long)(now_ms - m_last_sample_monotonic_ms)
                           : -1;
      long order_ticket = HistoryDealGetInteger(deal, DEAL_ORDER);
      double price = HistoryDealGetDouble(deal, DEAL_PRICE);
      bool inserted = InsertDeal(now_ms,
                                 HistoryDealGetInteger(deal, DEAL_TIME_MSC),
                                 deal,
                                 (ulong)order_ticket,
                                 (ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID),
                                 symbol,
                                 deal_magic,
                                 deal_type,
                                 HistoryDealGetInteger(deal, DEAL_ENTRY),
                                 HistoryDealGetInteger(deal, DEAL_REASON),
                                 volume,
                                 price,
                                 HistoryDealGetDouble(deal, DEAL_PROFIT),
                                 HistoryDealGetDouble(deal, DEAL_COMMISSION),
                                 HistoryDealGetDouble(deal, DEAL_SWAP),
                                 HistoryDealGetDouble(deal, DEAL_FEE),
                                 queue_penalty,
                                 manual_tarifa,
                                 deal_magic == m_magic ? 1 : 0,
                                 m_last_sample_id,
                                 signal_age_ms);
      InsertP8OrderEvent("FILL",
                         IntegerToString(HistoryDealGetInteger(deal, DEAL_REASON)),
                         (ulong)order_ticket,
                         deal,
                         -1,
                         deal_magic,
                         deal_type,
                         HistoryDealGetInteger(deal, DEAL_ENTRY),
                         0,
                         0,
                         price,
                         volume,
                         -1,
                         volume,
                         0,
                         "deal executado");
      return inserted;
   }

   int WriteHealth(const osc_mm_health_data &health, long last_trade_tick_msc, bool force = false){
      if(!SessionOpen())
         return 0;

      ulong now_ms = GetTickCount64();
      if(!force && m_last_health_monotonic_ms > 0
         && now_ms - m_last_health_monotonic_ms < OSC_DB_MM_P8_002_000_HEALTH_INTERVAL_MS)
         return 0;
      m_last_health_monotonic_ms = now_ms;

      return InsertHealth(TimeCurrent(),
                          TimeLocal(),
                          now_ms,
                          health,
                          m_last_sample_server_time,
                          (long)m_last_sample_monotonic_ms,
                          (long)m_last_book_monotonic_ms,
                          last_trade_tick_msc) ? 1 : -1;
   }

   void CloseP8Session(int stop_reason,
                       const osc_mm_health_data &health,
                       long last_trade_tick_msc){
      if(!SessionOpen())
         return;
      WriteHealth(health, last_trade_tick_msc, true);
      CloseSession(stop_reason);
   }
};

#endif
