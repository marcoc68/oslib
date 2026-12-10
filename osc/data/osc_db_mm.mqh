//+------------------------------------------------------------------+
//|                                                   osc_db_mm.mqh  |
//+------------------------------------------------------------------+
#ifndef OSC_DB_MM_MQH
#define OSC_DB_MM_MQH

#include <oslib/osc/data/osc_db.mqh>

struct osc_mm_sample_signals{
   double volatility_1s;
   double volatility_5s;
   double volatility_30s;
   int volatility_observations;
   double atr_m1;
   double ema_m1;
   double ema_slope_m1;
   int indicators_available;
   int trend_direction;
};

struct osc_mm_session_metadata{
   string ea_version;
   string account_currency;
   double tarifa;
   double queue_penalty;
   int queue_penalty_unit;
   int environment_delay_ms;
   double symbol_tick_size;
   double work_tick_size;
   double tick_multiplier;
   double tick_value;
   double tick_value_profit;
   double tick_value_loss;
   double contract_size;
   int symbol_digits;
   double volume_min;
   double volume_step;
   double volume_max;
   int ema_period;
   int atr_period;
   int trend_slope_bars;
   string trend_timeframe;
   long terminal_build;
};

struct osc_mm_health_data{
   long cycles_processed;
   long cycles_quoted;
   long tick_read_failures;
   long risk_time_blocked;
   long risk_daily_stop;
   long risk_summary_unavailable;
   long invalid_book;
   long excessive_spread;
   long invalid_depth;
   long inventory_limit;
   long disabled_quote_side;
   long samples_written;
   long order_requests;
   long order_request_failures;
   long server_order_events;
};

class osc_db_mm: public osc_db{
private:
   string m_session_id;
   long m_write_count;
   long m_write_failures;
   long m_last_write_monotonic_ms;
   int m_last_write_error;

   bool Execute(string sql, string operation)   {
      ResetLastError();
      if(!DatabaseExecute(m_db, sql))      {
         m_write_failures++;
         m_last_write_error = GetLastError();
         Print(operation, " falhou: ", m_last_write_error);
         return false;
      }

      m_write_count++;
      m_last_write_monotonic_ms = (long)GetTickCount64();
      return true;
   }

   bool EnsureColumn(string table, string column, string definition)   {
      int request = DatabasePrepare(m_db, "PRAGMA table_info(" + table + ")");
      if(request == INVALID_HANDLE)      {
         m_write_failures++;
         m_last_write_error = GetLastError();
         Print(__FUNCTION__, " falha ao consultar colunas de ", table, ": ", m_last_write_error);
         return false;
      }

      int encontrada = 0;
      string nomeColuna = "";
      while(DatabaseRead(request)) {
         if(DatabaseColumnText(request, 1, nomeColuna) && nomeColuna == column)  {
            encontrada = 1;
            break;
         }
      }
      DatabaseFinalize(request);
      if(encontrada)
         return true;

      return Execute("ALTER TABLE " + table + " ADD COLUMN " + column + " " + definition,
                     "Adicionar coluna " + table + "." + column);
   }

   long LastInsertId() {
      int request = DatabasePrepare(m_db, "SELECT last_insert_rowid()");
      if(request == INVALID_HANDLE) {
         m_write_failures++;
         m_last_write_error = GetLastError();
         Print(__FUNCTION__, " falha ao consultar o último ID: ", m_last_write_error);
         return 0;
      }

      long id = 0;
      if(!DatabaseRead(request) || !DatabaseColumnLong(request, 0, id)) {
         m_write_failures++;
         m_last_write_error = GetLastError();
         Print(__FUNCTION__, " falha ao ler o último ID: ", m_last_write_error);
      }
      DatabaseFinalize(request);
      return id;
   }

   bool CreateTables() {
      if(!Execute(
         "CREATE TABLE IF NOT EXISTS mm_sessions("
         "session_id TEXT PRIMARY KEY,"
         "started_server INTEGER, started_local INTEGER, started_monotonic_ms INTEGER, ended_server INTEGER,"
         "ended_local INTEGER, ended_monotonic_ms INTEGER, stop_reason INTEGER,"
         "account_login INTEGER, account_server TEXT, account_mode TEXT,"
         "symbol TEXT, magic INTEGER, lot REAL, max_position REAL,"
         "book_depth INTEGER, lambda REAL, alpha REAL, beta REAL, flow_decay REAL,"
         "inventory_k REAL, round_trip_cost REAL, margin REAL, volatility_factor REAL,"
         "volatility_decay REAL, requote_ticks INTEGER, interval_ms INTEGER,"
         "max_spread_ticks INTEGER, start_time TEXT,"
         "end_time TEXT, daily_loss_limit REAL, ea_version TEXT, account_currency TEXT,"
         "tarifa REAL, queue_penalty REAL, queue_penalty_unit INTEGER, environment_delay_ms INTEGER,"
         "symbol_tick_size REAL, work_tick_size REAL, tick_multiplier REAL,"
         "tick_value REAL, tick_value_profit REAL, tick_value_loss REAL,"
         "contract_size REAL, symbol_digits INTEGER, volume_min REAL, volume_step REAL,"
         "volume_max REAL, ema_period INTEGER, atr_period INTEGER, trend_slope_bars INTEGER,"
         "trend_timeframe TEXT, terminal_build INTEGER)", "Criar mm_sessions"))  {
         return false;
      }

      if(!Execute(
         "CREATE TABLE IF NOT EXISTS mm_samples("
         "sample_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,"
         "server_time INTEGER, receive_monotonic_ms INTEGER, bid REAL, ask REAL,"
         "spread REAL, bid_depth REAL, ask_depth REAL, imbalance REAL,"
         "flow_signal_ewma REAL, flow_volume_ewma REAL, flow_normalized REAL,"
         "mid REAL, microprice REAL, fair_price REAL, reserve_price REAL,"
         "position REAL, volatility REAL, quote_delta REAL, quote_bid REAL, quote_ask REAL,"
         "volatility_1s REAL, volatility_5s REAL, volatility_30s REAL,"
         "volatility_observations INTEGER, atr_m1 REAL, ema_m1 REAL, ema_slope_m1 REAL,"
         "trend_direction INTEGER)", "Criar mm_samples")) {
         return false;
      }

      if(!Execute(
         "CREATE TABLE IF NOT EXISTS mm_deals("
         "record_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,"
         "receive_monotonic_ms INTEGER, deal_time_msc INTEGER, deal_ticket INTEGER,"
         "order_ticket INTEGER, position_id INTEGER, symbol TEXT, magic INTEGER,"
         "deal_type INTEGER, entry_type INTEGER, reason INTEGER, volume REAL,"
         "price REAL, profit REAL, commission REAL, swap REAL, fee REAL,"
         "pedagio REAL, tarifa_manual REAL, is_ea INTEGER,"
         "signal_sample_id INTEGER, signal_age_ms INTEGER)", "Criar mm_deals"))  {
         return false;
      }

      if(!Execute(
         "CREATE TABLE IF NOT EXISTS mm_order_events("
         "event_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,"
         "server_time INTEGER, local_time INTEGER, monotonic_ms INTEGER,"
         "event_type TEXT, reason TEXT, order_ticket INTEGER, deal_ticket INTEGER,"
         "request_id INTEGER, symbol TEXT, magic INTEGER, order_type INTEGER, order_state INTEGER,"
         "requested_price REAL, previous_price REAL, execution_price REAL, requested_volume REAL,"
         "remaining_volume REAL, execution_volume REAL,"
         "retcode INTEGER, retcode_description TEXT, signal_sample_id INTEGER, signal_age_ms INTEGER,"
         "bid_levels TEXT, ask_levels TEXT)", "Criar mm_order_events")) {
         return false;
      }

      if(!Execute(
         "CREATE TABLE IF NOT EXISTS mm_health("
         "health_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,"
         "server_time INTEGER, local_time INTEGER, monotonic_ms INTEGER,"
         "cycles_processed INTEGER, cycles_quoted INTEGER, tick_read_failures INTEGER,"
         "risk_time_blocked INTEGER, risk_daily_stop INTEGER, risk_summary_unavailable INTEGER,"
         "invalid_book INTEGER, excessive_spread INTEGER, invalid_depth INTEGER,"
         "inventory_limit INTEGER, disabled_quote_side INTEGER, samples_written INTEGER,"
         "order_requests INTEGER, order_request_failures INTEGER, server_order_events INTEGER,"
         "last_sample_server_time INTEGER, last_sample_monotonic_ms INTEGER,"
         "last_book_monotonic_ms INTEGER, last_trade_tick_msc INTEGER,"
         "db_write_count INTEGER, db_write_failures INTEGER, last_db_write_monotonic_ms INTEGER,"
         "last_db_error INTEGER)", "Criar mm_health"))  {
         return false;
      }

      if(!EnsureColumn("mm_sessions", "started_monotonic_ms", "INTEGER")
         || !EnsureColumn("mm_sessions", "ea_version", "TEXT")
         || !EnsureColumn("mm_sessions", "account_currency", "TEXT")
         || !EnsureColumn("mm_sessions", "tarifa", "REAL")
         || !EnsureColumn("mm_sessions", "queue_penalty", "REAL")
         || !EnsureColumn("mm_sessions", "queue_penalty_unit", "INTEGER")
         || !EnsureColumn("mm_sessions", "environment_delay_ms", "INTEGER")
         || !EnsureColumn("mm_sessions", "symbol_tick_size", "REAL")
         || !EnsureColumn("mm_sessions", "work_tick_size", "REAL")
         || !EnsureColumn("mm_sessions", "tick_multiplier", "REAL")
         || !EnsureColumn("mm_sessions", "tick_value", "REAL")
         || !EnsureColumn("mm_sessions", "tick_value_profit", "REAL")
         || !EnsureColumn("mm_sessions", "tick_value_loss", "REAL")
         || !EnsureColumn("mm_sessions", "contract_size", "REAL")
         || !EnsureColumn("mm_sessions", "symbol_digits", "INTEGER")
         || !EnsureColumn("mm_sessions", "volume_min", "REAL")
         || !EnsureColumn("mm_sessions", "volume_step", "REAL")
         || !EnsureColumn("mm_sessions", "volume_max", "REAL")
         || !EnsureColumn("mm_sessions", "ema_period", "INTEGER")
         || !EnsureColumn("mm_sessions", "atr_period", "INTEGER")
         || !EnsureColumn("mm_sessions", "trend_slope_bars", "INTEGER")
         || !EnsureColumn("mm_sessions", "trend_timeframe", "TEXT")
         || !EnsureColumn("mm_sessions", "terminal_build", "INTEGER")
         || !EnsureColumn("mm_samples", "volatility_1s", "REAL")
         || !EnsureColumn("mm_samples", "volatility_5s", "REAL")
         || !EnsureColumn("mm_samples", "volatility_30s", "REAL")
         || !EnsureColumn("mm_samples", "volatility_observations", "INTEGER")
         || !EnsureColumn("mm_samples", "atr_m1", "REAL")
         || !EnsureColumn("mm_samples", "ema_m1", "REAL")
         || !EnsureColumn("mm_samples", "ema_slope_m1", "REAL")
         || !EnsureColumn("mm_samples", "trend_direction", "INTEGER")
         || !EnsureColumn("mm_deals", "signal_sample_id", "INTEGER")
         || !EnsureColumn("mm_deals", "signal_age_ms", "INTEGER")
         || !EnsureColumn("mm_deals", "pedagio", "REAL")
         || !EnsureColumn("mm_deals", "tarifa_manual", "REAL"))
         return false;

      if(!Execute("CREATE INDEX IF NOT EXISTS mm_samples_session_time "
         "ON mm_samples(session_id, server_time)", "Criar índice mm_samples")) {
         return false;
      }

      if(!Execute("CREATE INDEX IF NOT EXISTS mm_deals_session_time "
         "ON mm_deals(session_id, deal_time_msc)", "Criar índice mm_deals"))  {
         return false;
      }

      return Execute("CREATE INDEX IF NOT EXISTS mm_order_events_session_time "
         "ON mm_order_events(session_id, server_time)", "Criar índice mm_order_events");
   }

public:
   bool SessionOpen() {
      return m_session_id != "";
   }

   bool OpenSession(string dbname,
                    string symbol,
                    string server,
                    long account_login,
                    string account_mode,
                    long magic,
                    double lot,
                    double max_position,
                    int book_depth,
                    double lambda,
                    double alpha,
                    double beta,
                    double flow_decay,
                    double inventory_k,
                    double round_trip_cost,
                    double margin,
                    double volatility_factor,
                    double volatility_decay,
                    int requote_ticks,
                    int interval_ms,
                    int max_spread_ticks,
                    string start_time,
                    string end_time,
                    double daily_loss_limit,
                    const osc_mm_session_metadata &metadata) {
      if(!create_or_open(dbname))
         return false;
      m_write_count = 0;
      m_write_failures = 0;
      m_last_write_monotonic_ms = 0;
      m_last_write_error = 0;
      ResetLastError();
      Execute("PRAGMA busy_timeout=1000", "Configurar busy_timeout");
      if(!CreateTables()) {
         close();
         return false;
      }

      m_session_id = IntegerToString(account_login) + "-"
                   + IntegerToString((long)TimeLocal()) + "-"
                   + IntegerToString((long)GetTickCount64()) + "-"
                   + IntegerToString(magic);

      string sql = "INSERT INTO mm_sessions(session_id, started_server, started_local, started_monotonic_ms,"
                   "account_login, account_server, account_mode, symbol, magic, lot,"
                   "max_position, book_depth, lambda, alpha, beta, flow_decay, inventory_k,"
                   "round_trip_cost, margin, volatility_factor, volatility_decay,"
                   "requote_ticks, interval_ms, max_spread_ticks,"
                   "start_time, end_time, daily_loss_limit, ea_version, account_currency, tarifa,"
                   "queue_penalty, queue_penalty_unit, environment_delay_ms, symbol_tick_size, work_tick_size, tick_multiplier,"
                   "tick_value, tick_value_profit, tick_value_loss, contract_size, symbol_digits,"
                   "volume_min, volume_step, volume_max, ema_period, atr_period, trend_slope_bars,"
                   "trend_timeframe, terminal_build) VALUES(";
      sql += sqlText(m_session_id) + ",";
      sql += IntegerToString((long)TimeCurrent()) + ",";
      sql += IntegerToString((long)TimeLocal()) + ",";
      sql += IntegerToString((long)GetTickCount64()) + ",";
      sql += IntegerToString(account_login) + ",";
      sql += sqlText(server) + "," + sqlText(account_mode) + ",";
      sql += sqlText(symbol) + "," + IntegerToString(magic) + ",";
      sql += sqlNumber(lot) + "," + sqlNumber(max_position) + ",";
      sql += IntegerToString(book_depth) + "," + sqlNumber(lambda) + ",";
      sql += sqlNumber(alpha) + "," + sqlNumber(beta) + ",";
      sql += sqlNumber(flow_decay) + "," + sqlNumber(inventory_k) + ",";
      sql += sqlNumber(round_trip_cost) + "," + sqlNumber(margin) + ",";
      sql += sqlNumber(volatility_factor) + "," + sqlNumber(volatility_decay) + ",";
      sql += IntegerToString(requote_ticks) + "," + IntegerToString(interval_ms) + ",";
      sql += IntegerToString(max_spread_ticks) + ",";
      sql += sqlText(start_time) + "," + sqlText(end_time) + ",";
      sql += sqlNumber(daily_loss_limit) + ",";
      sql += sqlText(metadata.ea_version) + "," + sqlText(metadata.account_currency) + ",";
      sql += sqlNumber(metadata.tarifa) + "," + sqlNumber(metadata.queue_penalty) + ",";
      sql += IntegerToString(metadata.queue_penalty_unit) + ",";
      sql += IntegerToString(metadata.environment_delay_ms) + ",";
      sql += sqlNumber(metadata.symbol_tick_size) + "," + sqlNumber(metadata.work_tick_size) + ",";
      sql += sqlNumber(metadata.tick_multiplier) + "," + sqlNumber(metadata.tick_value) + ",";
      sql += sqlNumber(metadata.tick_value_profit) + "," + sqlNumber(metadata.tick_value_loss) + ",";
      sql += sqlNumber(metadata.contract_size) + "," + IntegerToString(metadata.symbol_digits) + ",";
      sql += sqlNumber(metadata.volume_min) + "," + sqlNumber(metadata.volume_step) + ",";
      sql += sqlNumber(metadata.volume_max) + "," + IntegerToString(metadata.ema_period) + ",";
      sql += IntegerToString(metadata.atr_period) + "," + IntegerToString(metadata.trend_slope_bars) + ",";
      sql += sqlText(metadata.trend_timeframe) + "," + IntegerToString(metadata.terminal_build) + ")";

      if(!Execute(sql, "Registrar sessão"))  {
         m_session_id = "";
         close();
         return false;
      }
      Print("Sessão de coleta SQLite iniciada: ", m_session_id);
      return true;
   }

   long InsertSample(datetime server_time,
                     ulong receive_monotonic_ms,
                     double bid,
                     double ask,
                     double bid_depth,
                     double ask_depth,
                     double imbalance,
                     double flow_signal_ewma,
                     double flow_volume_ewma,
                     double flow_normalized,
                     double mid,
                     double microprice,
                     double fair_price,
                     double reserve_price,
                     double position,
                     double volatility,
                     double quote_delta,
                     double quote_bid,
                     double quote_ask,
                     const osc_mm_sample_signals &signals) {
      string sql = "INSERT INTO mm_samples(session_id, server_time, receive_monotonic_ms,"
                   "bid, ask, spread, bid_depth, ask_depth, imbalance, flow_signal_ewma,"
                   "flow_volume_ewma, flow_normalized, mid, microprice, fair_price,"
                   "reserve_price, position, volatility, quote_delta, quote_bid, quote_ask,"
                   "volatility_1s, volatility_5s, volatility_30s, volatility_observations,"
                   "atr_m1, ema_m1, ema_slope_m1, trend_direction) VALUES(";
      sql += sqlText(m_session_id) + ",";
      sql += IntegerToString((long)server_time) + ",";
      sql += IntegerToString((long)receive_monotonic_ms) + ",";
      sql += sqlNumber(bid) + "," + sqlNumber(ask) + ",";
      sql += sqlNumber(ask - bid) + "," + sqlNumber(bid_depth) + ",";
      sql += sqlNumber(ask_depth) + "," + sqlNumber(imbalance) + ",";
      sql += sqlNumber(flow_signal_ewma) + "," + sqlNumber(flow_volume_ewma) + ",";
      sql += sqlNumber(flow_normalized) + "," + sqlNumber(mid) + ",";
      sql += sqlNumber(microprice) + "," + sqlNumber(fair_price) + ",";
      sql += sqlNumber(reserve_price) + "," + sqlNumber(position) + ",";
      sql += sqlNumber(volatility) + "," + sqlNumber(quote_delta) + ",";
      sql += sqlNumber(quote_bid) + "," + sqlNumber(quote_ask) + ",";
      sql += sqlNumber(signals.volatility_1s) + "," + sqlNumber(signals.volatility_5s) + ",";
      sql += sqlNumber(signals.volatility_30s) + "," + IntegerToString(signals.volatility_observations) + ",";
      sql += sqlNullableNumber(signals.atr_m1, signals.indicators_available) + ",";
      sql += sqlNullableNumber(signals.ema_m1, signals.indicators_available) + ",";
      sql += sqlNullableNumber(signals.ema_slope_m1, signals.indicators_available) + ",";
      sql += sqlNullableLong(signals.trend_direction, signals.indicators_available) + ")";

      if(!Execute(sql, "Gravar amostra"))
         return 0;
      return LastInsertId();
   }

   bool InsertDeal(ulong receive_monotonic_ms,
                  long deal_time_msc,
                  ulong deal_ticket,
                  ulong order_ticket,
                  ulong position_id,
                  string symbol,
                  long magic,
                  long deal_type,
                  long entry_type,
                  long reason,
                  double volume,
                  double price,
                  double profit,
                  double commission,
                  double swap,
                  double fee,
                  double pedagio,
                  double tarifa_manual,
                  int is_ea,
                  long signal_sample_id,
                  long signal_age_ms) {
      string sql = "INSERT INTO mm_deals(session_id, receive_monotonic_ms, deal_time_msc,"
                   "deal_ticket, order_ticket, position_id, symbol, magic, deal_type,"
                   "entry_type, reason, volume, price, profit, commission, swap, fee,"
                   "pedagio, tarifa_manual, is_ea,"
                   "signal_sample_id, signal_age_ms) VALUES(";
      sql += sqlText(m_session_id) + ",";
      sql += IntegerToString((long)receive_monotonic_ms) + ",";
      sql += IntegerToString(deal_time_msc) + ",";
      sql += IntegerToString((long)deal_ticket) + ",";
      sql += IntegerToString((long)order_ticket) + ",";
      sql += IntegerToString((long)position_id) + ",";
      sql += sqlText(symbol) + "," + IntegerToString(magic) + ",";
      sql += IntegerToString(deal_type) + "," + IntegerToString(entry_type) + ",";
      sql += IntegerToString(reason) + "," + sqlNumber(volume) + ",";
      sql += sqlNumber(price) + "," + sqlNumber(profit) + ",";
      sql += sqlNumber(commission) + "," + sqlNumber(swap) + ",";
      sql += sqlNumber(fee) + "," + sqlNumber(pedagio) + ",";
      sql += sqlNumber(tarifa_manual) + "," + IntegerToString(is_ea) + ",";
      sql += sqlNullableLong(signal_sample_id, signal_sample_id > 0) + ",";
      sql += sqlNullableLong(signal_age_ms, signal_sample_id > 0) + ")";

      if(!Execute(sql, "Gravar deal " + IntegerToString((long)deal_ticket)))
         return false;
      return true;
   }

   bool InsertOrderEvent(datetime server_time,
                         datetime local_time,
                         ulong monotonic_ms,
                         string event_type,
                         string reason,
                         ulong order_ticket,
                         ulong deal_ticket,
                         long request_id,
                         string symbol,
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
                         string retcode_description,
                         long signal_sample_id,
                         long signal_age_ms,
                         string bid_levels,
                         string ask_levels) {
      string sql = "INSERT INTO mm_order_events(session_id, server_time, local_time, monotonic_ms,"
                   "event_type, reason, order_ticket, deal_ticket, request_id, symbol, magic,"
                   "order_type, order_state, requested_price, previous_price, execution_price,"
                   "requested_volume, remaining_volume, execution_volume, retcode, retcode_description,"
                   "signal_sample_id, signal_age_ms,"
                   "bid_levels, ask_levels) VALUES(";
      sql += sqlText(m_session_id) + "," + IntegerToString((long)server_time) + ",";
      sql += IntegerToString((long)local_time) + "," + IntegerToString((long)monotonic_ms) + ",";
      sql += sqlText(event_type) + "," + sqlText(reason) + ",";
      sql += sqlNullableLong((long)order_ticket, order_ticket > 0) + ",";
      sql += sqlNullableLong((long)deal_ticket, deal_ticket > 0) + ",";
      sql += sqlNullableLong(request_id, request_id >= 0) + ",";
      sql += sqlText(symbol) + "," + IntegerToString(magic) + ",";
      sql += IntegerToString(order_type) + "," + IntegerToString(order_state) + ",";
      sql += sqlNullableNumber(requested_price, requested_price > 0) + ",";
      sql += sqlNullableNumber(previous_price, previous_price > 0) + ",";
      sql += sqlNullableNumber(execution_price, execution_price > 0) + ",";
      sql += sqlNullableNumber(requested_volume, requested_volume > 0) + ",";
      sql += sqlNullableNumber(remaining_volume, remaining_volume >= 0) + ",";
      sql += sqlNullableNumber(execution_volume, execution_volume > 0) + ",";
      sql += IntegerToString(retcode) + "," + sqlText(retcode_description) + ",";
      sql += sqlNullableLong(signal_sample_id, signal_sample_id > 0) + ",";
      sql += sqlNullableLong(signal_age_ms, signal_sample_id > 0) + ",";
      sql += sqlText(bid_levels) + "," + sqlText(ask_levels) + ")";

      return Execute(sql, "Gravar evento de ordem " + event_type);
   }

   bool InsertHealth(datetime server_time,
                     datetime local_time,
                     ulong monotonic_ms,
                     const osc_mm_health_data &health,
                     datetime last_sample_server_time,
                     long last_sample_monotonic_ms,
                     long last_book_monotonic_ms,
                     long last_trade_tick_msc) {
      string sql = "INSERT INTO mm_health(session_id, server_time, local_time, monotonic_ms,"
                   "cycles_processed, cycles_quoted, tick_read_failures, risk_time_blocked,"
                   "risk_daily_stop, risk_summary_unavailable, invalid_book, excessive_spread,"
                   "invalid_depth, inventory_limit, disabled_quote_side, samples_written,"
                   "order_requests, order_request_failures, server_order_events,"
                   "last_sample_server_time, last_sample_monotonic_ms, last_book_monotonic_ms,"
                   "last_trade_tick_msc, db_write_count, db_write_failures,"
                   "last_db_write_monotonic_ms, last_db_error) VALUES(";
      sql += sqlText(m_session_id) + "," + IntegerToString((long)server_time) + ",";
      sql += IntegerToString((long)local_time) + "," + IntegerToString((long)monotonic_ms) + ",";
      sql += IntegerToString(health.cycles_processed) + "," + IntegerToString(health.cycles_quoted) + ",";
      sql += IntegerToString(health.tick_read_failures) + "," + IntegerToString(health.risk_time_blocked) + ",";
      sql += IntegerToString(health.risk_daily_stop) + "," + IntegerToString(health.risk_summary_unavailable) + ",";
      sql += IntegerToString(health.invalid_book) + "," + IntegerToString(health.excessive_spread) + ",";
      sql += IntegerToString(health.invalid_depth) + "," + IntegerToString(health.inventory_limit) + ",";
      sql += IntegerToString(health.disabled_quote_side) + "," + IntegerToString(health.samples_written) + ",";
      sql += IntegerToString(health.order_requests) + "," + IntegerToString(health.order_request_failures) + ",";
      sql += IntegerToString(health.server_order_events) + ",";
      sql += sqlNullableLong((long)last_sample_server_time, last_sample_server_time > 0) + ",";
      sql += sqlNullableLong(last_sample_monotonic_ms, last_sample_monotonic_ms > 0) + ",";
      sql += sqlNullableLong(last_book_monotonic_ms, last_book_monotonic_ms > 0) + ",";
      sql += sqlNullableLong(last_trade_tick_msc, last_trade_tick_msc >= 0) + ",";
      sql += IntegerToString(m_write_count) + "," + IntegerToString(m_write_failures) + ",";
      sql += sqlNullableLong(m_last_write_monotonic_ms, m_last_write_monotonic_ms > 0) + ",";
      sql += IntegerToString(m_last_write_error) + ")";

      return Execute(sql, "Gravar saúde da coleta");
   }

   void CloseSession(int stop_reason) {
      if(m_session_id == "")
         return;

      string sql = "UPDATE mm_sessions SET ended_server="
                   + IntegerToString((long)TimeCurrent())
                   + ", ended_local=" + IntegerToString((long)TimeLocal())
                   + ", ended_monotonic_ms=" + IntegerToString((long)GetTickCount64())
                   + ", stop_reason=" + IntegerToString(stop_reason)
                   + " WHERE session_id=" + sqlText(m_session_id);
      Execute(sql, "Finalizar sessão");
      close();
      m_session_id = "";
   }
};

#endif