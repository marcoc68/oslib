//+------------------------------------------------------------------+
//|                                                   osc_db_mm.mqh  |
//+------------------------------------------------------------------+
#ifndef OSC_DB_MM_MQH
#define OSC_DB_MM_MQH

#include <oslib/osc/data/osc_db.mqh>

class osc_db_mm: public osc_db
{
private:
   string m_session_id;

   string SqlText(string value)
   {
      StringReplace(value, "'", "''");
      return "'" + value + "'";
   }

   string SqlNumber(double value)
   {
      return DoubleToString(value, 16);
   }

   bool CreateTables()
   {
      if(!DatabaseExecute(m_db,
         "CREATE TABLE IF NOT EXISTS mm_sessions("
         "session_id TEXT PRIMARY KEY,"
         "started_server INTEGER, started_local INTEGER, ended_server INTEGER,"
         "ended_local INTEGER, ended_monotonic_ms INTEGER, stop_reason INTEGER,"
         "account_login INTEGER, account_server TEXT, account_mode TEXT,"
         "symbol TEXT, magic INTEGER, lot REAL, max_position REAL,"
         "book_depth INTEGER, lambda REAL, alpha REAL, beta REAL, flow_decay REAL,"
         "inventory_k REAL, round_trip_cost REAL, margin REAL, volatility_factor REAL,"
         "volatility_decay REAL, requote_ticks INTEGER, interval_ms INTEGER,"
         "max_spread_ticks INTEGER, take_profit_ticks INTEGER, start_time TEXT,"
         "end_time TEXT, daily_loss_limit REAL)"))
      {
         Print(__FUNCTION__, " falha ao criar mm_sessions: ", GetLastError());
         return false;
      }

      if(!DatabaseExecute(m_db,
         "CREATE TABLE IF NOT EXISTS mm_samples("
         "sample_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,"
         "server_time INTEGER, receive_monotonic_ms INTEGER, bid REAL, ask REAL,"
         "spread REAL, bid_depth REAL, ask_depth REAL, imbalance REAL,"
         "flow_signal_ewma REAL, flow_volume_ewma REAL, flow_normalized REAL,"
         "mid REAL, microprice REAL, fair_price REAL, reserve_price REAL,"
         "position REAL, volatility REAL, quote_delta REAL, quote_bid REAL, quote_ask REAL)"))
      {
         Print(__FUNCTION__, " falha ao criar mm_samples: ", GetLastError());
         return false;
      }

      if(!DatabaseExecute(m_db,
         "CREATE TABLE IF NOT EXISTS mm_deals("
         "record_id INTEGER PRIMARY KEY AUTOINCREMENT, session_id TEXT,"
         "receive_monotonic_ms INTEGER, deal_time_msc INTEGER, deal_ticket INTEGER,"
         "order_ticket INTEGER, position_id INTEGER, symbol TEXT, magic INTEGER,"
         "deal_type INTEGER, entry_type INTEGER, reason INTEGER, volume REAL,"
         "price REAL, profit REAL, commission REAL, swap REAL, fee REAL, is_ea INTEGER)"))
      {
         Print(__FUNCTION__, " falha ao criar mm_deals: ", GetLastError());
         return false;
      }

      if(!DatabaseExecute(m_db,
         "CREATE INDEX IF NOT EXISTS mm_samples_session_time "
         "ON mm_samples(session_id, server_time)"))
      {
         Print(__FUNCTION__, " falha ao criar índice mm_samples: ", GetLastError());
         return false;
      }

      if(!DatabaseExecute(m_db,
         "CREATE INDEX IF NOT EXISTS mm_deals_session_time "
         "ON mm_deals(session_id, deal_time_msc)"))
      {
         Print(__FUNCTION__, " falha ao criar índice mm_deals: ", GetLastError());
         return false;
      }
      return true;
   }

public:
   bool SessionOpen()
   {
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
                    int take_profit_ticks,
                    string start_time,
                    string end_time,
                    double daily_loss_limit)
   {
      if(!create_or_open(dbname))
         return false;
      ResetLastError();
      if(!DatabaseExecute(m_db, "PRAGMA busy_timeout=1000"))
         Print(__FUNCTION__, " não foi possível configurar busy_timeout: ", GetLastError());
      if(!CreateTables())
      {
         close();
         return false;
      }

      m_session_id = IntegerToString(account_login) + "-"
                   + IntegerToString((long)TimeLocal()) + "-"
                   + IntegerToString((long)GetTickCount64()) + "-"
                   + IntegerToString(magic);

      string sql = "INSERT INTO mm_sessions(session_id, started_server, started_local,"
                   "account_login, account_server, account_mode, symbol, magic, lot,"
                   "max_position, book_depth, lambda, alpha, beta, flow_decay, inventory_k,"
                   "round_trip_cost, margin, volatility_factor, volatility_decay,"
                   "requote_ticks, interval_ms, max_spread_ticks, take_profit_ticks,"
                   "start_time, end_time, daily_loss_limit) VALUES(";
      sql += SqlText(m_session_id) + ",";
      sql += IntegerToString((long)TimeCurrent()) + ",";
      sql += IntegerToString((long)TimeLocal()) + ",";
      sql += IntegerToString(account_login) + ",";
      sql += SqlText(server) + "," + SqlText(account_mode) + ",";
      sql += SqlText(symbol) + "," + IntegerToString(magic) + ",";
      sql += SqlNumber(lot) + "," + SqlNumber(max_position) + ",";
      sql += IntegerToString(book_depth) + "," + SqlNumber(lambda) + ",";
      sql += SqlNumber(alpha) + "," + SqlNumber(beta) + ",";
      sql += SqlNumber(flow_decay) + "," + SqlNumber(inventory_k) + ",";
      sql += SqlNumber(round_trip_cost) + "," + SqlNumber(margin) + ",";
      sql += SqlNumber(volatility_factor) + "," + SqlNumber(volatility_decay) + ",";
      sql += IntegerToString(requote_ticks) + "," + IntegerToString(interval_ms) + ",";
      sql += IntegerToString(max_spread_ticks) + "," + IntegerToString(take_profit_ticks) + ",";
      sql += SqlText(start_time) + "," + SqlText(end_time) + ",";
      sql += SqlNumber(daily_loss_limit) + ")";

      if(!DatabaseExecute(m_db, sql))
      {
         Print(__FUNCTION__, " falha ao registrar sessão: ", GetLastError());
         m_session_id = "";
         close();
         return false;
      }
      Print("Sessão de coleta SQLite iniciada: ", m_session_id);
      return true;
   }

   bool InsertSample(datetime server_time,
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
                     double quote_ask)
   {
      string sql = "INSERT INTO mm_samples(session_id, server_time, receive_monotonic_ms,"
                   "bid, ask, spread, bid_depth, ask_depth, imbalance, flow_signal_ewma,"
                   "flow_volume_ewma, flow_normalized, mid, microprice, fair_price,"
                   "reserve_price, position, volatility, quote_delta, quote_bid, quote_ask) VALUES(";
      sql += SqlText(m_session_id) + ",";
      sql += IntegerToString((long)server_time) + ",";
      sql += IntegerToString((long)receive_monotonic_ms) + ",";
      sql += SqlNumber(bid) + "," + SqlNumber(ask) + ",";
      sql += SqlNumber(ask - bid) + "," + SqlNumber(bid_depth) + ",";
      sql += SqlNumber(ask_depth) + "," + SqlNumber(imbalance) + ",";
      sql += SqlNumber(flow_signal_ewma) + "," + SqlNumber(flow_volume_ewma) + ",";
      sql += SqlNumber(flow_normalized) + "," + SqlNumber(mid) + ",";
      sql += SqlNumber(microprice) + "," + SqlNumber(fair_price) + ",";
      sql += SqlNumber(reserve_price) + "," + SqlNumber(position) + ",";
      sql += SqlNumber(volatility) + "," + SqlNumber(quote_delta) + ",";
      sql += SqlNumber(quote_bid) + "," + SqlNumber(quote_ask) + ")";

      if(!DatabaseExecute(m_db, sql))
      {
         Print(__FUNCTION__, " falha ao gravar amostra: ", GetLastError());
         return false;
      }
      return true;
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
                  int is_ea)
   {
      string sql = "INSERT INTO mm_deals(session_id, receive_monotonic_ms, deal_time_msc,"
                   "deal_ticket, order_ticket, position_id, symbol, magic, deal_type,"
                   "entry_type, reason, volume, price, profit, commission, swap, fee, is_ea) VALUES(";
      sql += SqlText(m_session_id) + ",";
      sql += IntegerToString((long)receive_monotonic_ms) + ",";
      sql += IntegerToString(deal_time_msc) + ",";
      sql += IntegerToString((long)deal_ticket) + ",";
      sql += IntegerToString((long)order_ticket) + ",";
      sql += IntegerToString((long)position_id) + ",";
      sql += SqlText(symbol) + "," + IntegerToString(magic) + ",";
      sql += IntegerToString(deal_type) + "," + IntegerToString(entry_type) + ",";
      sql += IntegerToString(reason) + "," + SqlNumber(volume) + ",";
      sql += SqlNumber(price) + "," + SqlNumber(profit) + ",";
      sql += SqlNumber(commission) + "," + SqlNumber(swap) + ",";
      sql += SqlNumber(fee) + "," + IntegerToString(is_ea) + ")";

      if(!DatabaseExecute(m_db, sql))
      {
         Print(__FUNCTION__, " falha ao gravar deal ", deal_ticket, ": ", GetLastError());
         return false;
      }
      return true;
   }

   void CloseSession(int stop_reason)
   {
      if(m_session_id == "")
         return;

      string sql = "UPDATE mm_sessions SET ended_server="
                   + IntegerToString((long)TimeCurrent())
                   + ", ended_local=" + IntegerToString((long)TimeLocal())
                   + ", ended_monotonic_ms=" + IntegerToString((long)GetTickCount64())
                   + ", stop_reason=" + IntegerToString(stop_reason)
                   + " WHERE session_id=" + SqlText(m_session_id);
      if(!DatabaseExecute(m_db, sql))
         Print(__FUNCTION__, " falha ao finalizar sessão: ", GetLastError());
      close();
      m_session_id = "";
   }
};

#endif