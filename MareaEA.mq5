//+------------------------------------------------------------------+
//|                                                     MareaEA.mq5  |
//|   Marea EA - Mean reversion: fades the extremes of the           |
//|   80-bar H4 range on EURUSD.                                     |
//+------------------------------------------------------------------+
//
//  HOW IT WORKS, IN SHORT
//
//  1. On every new bar the EA looks back at the last 80 closed bars
//     and takes the highest high and the lowest low. That is "the range".
//  2. It then checks where the last closed bar ended inside that range:
//        0% = on the low, 100% = on the high.
//  3. If the close is in the bottom 5% of the range it BUYS.
//     If it is in the top 5% it SELLS.
//     The idea is that price tends to come back toward the middle
//     after touching an extreme (mean reversion), so we trade against
//     the last move, not with it.
//  4. Every trade gets a stop loss and is closed after a fixed number
//     of bars if nothing happened. Take profit, breakeven and trailing
//     are optional and off by default.
//
//  Everything is done on the CLOSED bar (index 1), never on the bar
//  that is still forming, so signals do not repaint.
//
//+------------------------------------------------------------------+
#property copyright "Marea EA - H4 range-fade strategy"
#property version   "1.50"
#property description "Mean-reversion EA that fades the extremes of the price range."
#property description "Runs on the chart timeframe. Designed and validated on EURUSD H4; default parameters sit on a wide plateau: do not over-optimize."

#include <Trade\Trade.mqh>
CTrade trade;                            // standard MT5 helper for sending orders

//--- Lot sizing mode
enum ENUM_LOT_MODE
  {
   LOT_FIXED   = 0,   // Fixed lot
   LOT_PERCENT = 1    // % of balance
  };

//--- How the range and the entry signal are built.
//    Threshold is a fraction of the range: 0.05 = the outer 5% on each side.
input group           "=== Signal ==="
input int             LookbackBars   = 80;      // Range lookback (bars)
input double          Threshold      = 0.05;    // Extreme threshold
input int             WarmupBars     = 100;     // Min history bars

//--- The bar containing the daily rollover has a very wide spread, so its
//    high/low are fake. This filter simply skips the signal on that bar.
input group           "=== Rollover filter ==="
input bool            SkipRollover     = true;  // Skip rollover bar
input int             GMTOffsetWinter  = 2;     // Server GMT offset (winter)
input bool            ServerUsesUS_DST = true;  // Server follows US DST

//--- How a trade is closed. The time exit is the main one: if the trade
//    has not worked after TimeoutBars bars, it is closed anyway.
input group           "=== Exit ==="
input double          StopLossPips   = 250.0;   // Stop loss (pips)
input int             TimeoutBars    = 36;      // Time exit (bars)
input bool            UseRangeTP     = false;   // Range take profit
input double          TPRangeFraction = 0.50;   // TP position in range (0-1)

//--- Optional stop-loss management. Both are disabled by default (0 = off).
input group           "=== Breakeven / Trailing ==="
input double          BreakEvenPips     = 0.0;  // Breakeven trigger (pips, 0 = off)
input double          BreakEvenLockPips = 1.0;  // Breakeven lock (pips)
input double          TrailingStartPips = 0.0;  // Trailing start (pips, 0 = off)
input double          TrailingStopPips  = 50.0; // Trailing distance (pips)

//--- Position size and how many trades can stay open at the same time.
input group           "=== Money management ==="
input ENUM_LOT_MODE   LotMode        = LOT_FIXED; // Lot mode
input double          FixedLots      = 0.01;    // Fixed lot
input double          BalancePercent = 1.0;     // Balance %
input int             MaxPositions   = 20;      // Max positions (0 = unlimited)

//--- Cosmetics only: info panel and range lines drawn on the chart.
//    None of this affects the trading logic.
input group           "=== Panel & chart ==="
input bool             ShowPanel      = true;               // Show panel
input int              PanelX         = 10;                 // Panel X offset
input int              PanelY         = 90;                 // Panel Y offset
input color            PanelTextColor = clrWhite;           // Panel text color
input color            PanelBGColor   = C'25,35,55';        // Panel background color
input bool             ShowRangeLines = true;               // Show range lines
input color            RangeLineColor = clrDodgerBlue;      // Range line color
input color            EntryZoneColor = clrOrangeRed;       // Entry zone color

//--- The magic number tags our orders so the EA never touches
//    positions opened by hand or by another EA.
input group           "=== Technical ==="
input ulong           MagicNumber    = 20260718;   // Magic number
input int             SlippagePoints = 20;         // Max slippage (points)
input double          MaxSpreadPips  = 0.0;        // Max spread (pips, 0 = off)
input string          TradeComment   = "Marea EA"; // Order comment

//--- globals
const string PFX      = "MareaEA_";      // prefix for every chart object we create
const int    PANEL_LINES = 10;
datetime  g_lastBar = 0;                 // open time of the last bar we processed
double    g_pip     = 0.0;               // size of one pip for this symbol
int       g_barSec  = 0;     // seconds per bar of the working timeframe
double    g_hh      = 0.0;   // cached range high (last closed bars)
double    g_ll      = 0.0;   // cached range low
double    g_rng     = 0.0;   // cached range size

//+------------------------------------------------------------------+
//| Startup: check the settings, prepare the pip size, warn the user  |
//| about anything that would silently break the strategy.            |
//+------------------------------------------------------------------+
int OnInit()
  {
   //--- input validation
   if(LookbackBars < 2 || WarmupBars < 0 ||
      Threshold <= 0.0 || Threshold >= 0.5 ||
      StopLossPips <= 0.0 || TimeoutBars < 1 ||
      MaxSpreadPips < 0.0 ||
      (UseRangeTP && (TPRangeFraction <= 0.0 || TPRangeFraction >= 1.0)) ||
      BreakEvenPips < 0.0 || BreakEvenLockPips < 0.0 ||
      TrailingStartPips < 0.0 ||
      (TrailingStartPips > 0.0 && TrailingStopPips <= 0.0) ||
      FixedLots <= 0.0 || BalancePercent <= 0.0 ||
      MaxPositions < 0 ||
      GMTOffsetWinter < -12 || GMTOffsetWinter > 12)
     {
      Print("Marea EA: invalid input parameters.");
      
     }

   g_barSec = PeriodSeconds(PERIOD_CURRENT);
   if(g_barSec <= 0)
     {
      Print("Marea EA: unable to read the chart timeframe.");
      return(INIT_FAILED);
     }
   Print("Marea EA: running on ", TimeframeName(), " (validated defaults refer to H4).");

   //--- on 5- and 3-digit quotes one pip is ten points, otherwise one point
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   g_pip  = (dg == 3 || dg == 5) ? _Point * 10.0 : _Point;

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);

   //--- netting account check: multiple independent positions need hedging
   if(MaxPositions != 1)   // >1 or 0 (unlimited)
     {
      ENUM_ACCOUNT_MARGIN_MODE mm =
         (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
      if(mm != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
        {
         Print("Marea EA: this account uses NETTING position accounting. ",
               "Entries on the same symbol are merged into one net position: ",
               "per-position stop loss and the ", TimeoutBars,
               "-bar time exit will NOT work as designed. ",
               "A HEDGING account is required when MaxPositions is greater than 1. ",
               "Set MaxPositions = 1 to run on this account.");
        }
     }

   //--- diagnostic: show the rollover hour computed with the current GMT settings
   //    Check this line in the Experts log: if it does not match your broker,
   //    fix GMTOffsetWinter instead of guessing.
   if(SkipRollover)
     {
      datetime now = TimeCurrent();
      if(now > 0)
         Print("Marea EA: rollover filter active. Computed rollover hour (server time) = ",
               RolloverHourAt(now),
               "  [GMTOffsetWinter=", GMTOffsetWinter,
               ", ServerUsesUS_DST=", (ServerUsesUS_DST ? "true" : "false"),
               "]. Expected 0 for GMT+2/+3 brokers.");
     }
   else
      Print("Marea EA: rollover filter DISABLED.");

   if(UIAllowed() && ShowPanel)
     {
      CreatePanel();
      EventSetTimer(1);                 // panel/clock refresh once per second
     }

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Shutdown: stop the timer and clean the chart from our objects.    |
//| Open positions are left alone on purpose.                         |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   EventKillTimer();
   ObjectsDeleteAll(0, PFX);
   ChartRedraw();
  }

//+------------------------------------------------------------------+
//| Panel refresh: once per second, independent of incoming ticks    |
//+------------------------------------------------------------------+
void OnTimer()
  {
   if(UIAllowed() && ShowPanel)
      UpdatePanel();
  }

//+------------------------------------------------------------------+
//| Main loop. Breakeven and trailing need every tick, but the        |
//| signal is checked only once, when a new bar opens.                |
//+------------------------------------------------------------------+
void OnTick()
  {
   //--- per-tick position management (only when enabled)
   if(BreakEvenPips > 0.0 || TrailingStartPips > 0.0)
      ManageBreakEvenTrailing();

   datetime bt = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(bt == 0) return;                  // history not ready yet

   //--- the open time of the current bar changed => a new bar just started
   if(bt != g_lastBar)                  // once per bar
     {
      g_lastBar = bt;
      UpdateRangeCache();
      ManageOpenPositions();            // exits (timeout) first
      CheckForEntry();                  // then entries
      if(UIAllowed() && ShowRangeLines)
         UpdateRangeLines();
     }
  }

//+------------------------------------------------------------------+
//| Short name of the working timeframe (e.g. "H4", "M15")           |
//+------------------------------------------------------------------+
string TimeframeName()
  {
   string s = EnumToString(Period());   // e.g. "PERIOD_H4"
   return StringSubstr(s, 7);           // cut the "PERIOD_" part
  }

//+------------------------------------------------------------------+
//| False in non-visual tester / optimization (no UI needed)         |
//+------------------------------------------------------------------+
//  Drawing objects during an optimization run costs a lot of time
//  and nobody sees them anyway.
//+------------------------------------------------------------------+
bool UIAllowed()
  {
   if(MQLInfoInteger(MQL_OPTIMIZATION)) return false;
   if(MQLInfoInteger(MQL_TESTER) && !MQLInfoInteger(MQL_VISUAL_MODE)) return false;
   return true;
  }

//+------------------------------------------------------------------+
//| Day of the Nth Sunday of a given month/year (1-based)            |
//+------------------------------------------------------------------+
int NthSundayDay(int year, int month, int nth)
  {
   MqlDateTime d;
   d.year = year; d.mon = month; d.day = 1;
   d.hour = 0; d.min = 0; d.sec = 0;
   datetime t = StructToTime(d);
   MqlDateTime r;
   TimeToStruct(t, r);
   //--- how many days from the 1st of the month to the first Sunday
   int firstSunday = 1 + ((7 - r.day_of_week) % 7);
   return firstSunday + 7 * (nth - 1);
  }

//+------------------------------------------------------------------+
//| True if US daylight saving time is active at the given GMT time  |
//| (2nd Sunday of March 02:00 -> 1st Sunday of November 02:00, NY)  |
//+------------------------------------------------------------------+
bool IsUS_DST(datetime gmt)
  {
   datetime ny = gmt - 5 * 3600;        // New York standard time (GMT-5)
   MqlDateTime t;
   TimeToStruct(ny, t);

   //--- easy cases first: deep winter and deep summer
   if(t.mon < 3 || t.mon > 11) return false;
   if(t.mon > 3 && t.mon < 11) return true;

   //--- March: DST starts on the 2nd Sunday at 02:00
   if(t.mon == 3)
     {
      int d2 = NthSundayDay(t.year, 3, 2);
      if(t.day != d2) return (t.day > d2);
      return (t.hour >= 2);
     }
   // November
   //--- DST ends on the 1st Sunday at 02:00
   int d1 = NthSundayDay(t.year, 11, 1);
   if(t.day != d1) return (t.day < d1);
   return (t.hour < 2);
  }

//+------------------------------------------------------------------+
//| Rollover hour in SERVER time for the given server timestamp.     |
//| Rollover = 17:00 New York = 22:00 GMT (winter) / 21:00 (summer). |
//+------------------------------------------------------------------+
int RolloverHourAt(datetime serverTime)
  {
   //--- good enough approximation of GMT: the one hour of error during
   //    DST does not change which hour rollover falls in
   datetime gmtApprox = serverTime - (datetime)(GMTOffsetWinter * 3600);
   bool dst = IsUS_DST(gmtApprox);

   int gmtRollover   = dst ? 21 : 22;
   int currentOffset = GMTOffsetWinter + ((dst && ServerUsesUS_DST) ? 1 : 0);

   int h = (gmtRollover + currentOffset) % 24;
   if(h < 0) h += 24;
   return h;
  }

//+------------------------------------------------------------------+
//| True if the signal bar is polluted by the daily rollover:        |
//| the rollover instant falls inside the bar or on its close.       |
//| Auto-disabled on D1 and above (every bar would contain it).      |
//+------------------------------------------------------------------+
bool BarHitsRollover(datetime barOpen)
  {
   if(g_barSec >= 86400) return false;  // filter meaningless on D1+

   int      rollHour = RolloverHourAt(barOpen);
   datetime barClose = barOpen + g_barSec;

   //--- rollover instants on the calendar days spanned by the bar
   //    (one day before and after too, so bars crossing midnight are covered)
   for(datetime day = barOpen - 86400; day <= barClose + 86400; day += 86400)
     {
      MqlDateTime d;
      TimeToStruct(day, d);
      d.hour = rollHour; d.min = 0; d.sec = 0;
      datetime roll = StructToTime(d);
      if(roll > barOpen && roll <= barClose) return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
//| Refresh the cached range values (last LookbackBars closed bars)  |
//+------------------------------------------------------------------+
//  Note the shift = 1 in iHighest/iLowest: the bar still forming is
//  excluded, so the range never changes while a bar is running.
//+------------------------------------------------------------------+
void UpdateRangeCache()
  {
   g_hh = 0.0; g_ll = 0.0; g_rng = 0.0;
   //--- not enough history yet: leave the range at zero, no trading
   if(Bars(_Symbol, PERIOD_CURRENT) < WarmupBars + LookbackBars) return;

   int iH = iHighest(_Symbol, PERIOD_CURRENT, MODE_HIGH, LookbackBars, 1);
   int iL = iLowest (_Symbol, PERIOD_CURRENT, MODE_LOW,  LookbackBars, 1);
   if(iH < 0 || iL < 0) return;

   g_hh  = iHigh(_Symbol, PERIOD_CURRENT, iH);
   g_ll  = iLow (_Symbol, PERIOD_CURRENT, iL);
   g_rng = g_hh - g_ll;
  }

//+------------------------------------------------------------------+
//| Close positions that exceeded the timeout                        |
//+------------------------------------------------------------------+
//  The trade is closed when it is TimeoutBars bars old, no matter if
//  it is winning or losing. This is the main exit of the strategy.
//+------------------------------------------------------------------+
void ManageOpenPositions()
  {
   //--- backwards loop: closing a position shifts the list
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(!PositionSelectByTicket(tk)) continue;
      //--- only our own trades on this symbol
      if(PositionGetInteger(POSITION_MAGIC) != (long)MagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;

      //--- how many bars ago the position was opened
      datetime tOpen = (datetime)PositionGetInteger(POSITION_TIME);
      int shift = iBarShift(_Symbol, PERIOD_CURRENT, tOpen, false);
      if(shift >= TimeoutBars)
        {
         if(!trade.PositionClose(tk))
            Print("Marea EA: failed to close position #", tk,
                  " retcode=", trade.ResultRetcode(),
                  " (", trade.ResultRetcodeDescription(), ")");
        }
     }
  }

//+------------------------------------------------------------------+
//| Breakeven and trailing stop (runs on every tick when enabled)    |
//+------------------------------------------------------------------+
//  Trailing wins over breakeven when both are triggered, and the stop
//  is only ever moved closer to profit, never back.
//+------------------------------------------------------------------+
void ManageBreakEvenTrailing()
  {
   int dg = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   //--- broker's minimum distance between price and stop loss
   double stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0) return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(!PositionSelectByTicket(tk)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)MagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;

      long   ptype = PositionGetInteger(POSITION_TYPE);
      double entry = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      bool   isBuy = (ptype == POSITION_TYPE_BUY);

      //--- current profit in pips, using the price we would close at
      double profitPips = (isBuy ? bid - entry : entry - ask) / g_pip;

      double newSL = 0.0;
      if(TrailingStartPips > 0.0 && profitPips >= TrailingStartPips)
         newSL = isBuy ? bid - TrailingStopPips * g_pip
                       : ask + TrailingStopPips * g_pip;
      else if(BreakEvenPips > 0.0 && profitPips >= BreakEvenPips)
         newSL = isBuy ? entry + BreakEvenLockPips * g_pip
                       : entry - BreakEvenLockPips * g_pip;

      if(newSL <= 0.0) continue;        // no condition met, nothing to do
      newSL = NormalizeDouble(newSL, dg);

      //--- only move the SL in the position's favor
      if(isBuy)
        {
         if(curSL > 0.0 && newSL <= curSL + _Point / 2.0) continue;
         if(newSL > bid - stopsLevel) continue;   // respect min stop distance
        }
      else
        {
         if(curSL > 0.0 && newSL >= curSL - _Point / 2.0) continue;
         if(newSL < ask + stopsLevel) continue;
        }

      if(!trade.PositionModify(tk, newSL, curTP))
         Print("Marea EA: SL modify failed on #", tk,
               " retcode=", trade.ResultRetcode(),
               " (", trade.ResultRetcodeDescription(), ")");
     }
  }

//+------------------------------------------------------------------+
//| Evaluate the signal on the last CLOSED H4 bar                    |
//+------------------------------------------------------------------+
//  Close in the bottom 5% of the range -> buy.
//  Close in the top 5% of the range    -> sell.
//+------------------------------------------------------------------+
void CheckForEntry()
  {
   if(g_rng <= 0.0) return;             // cache not ready / no history
   if(MaxPositions > 0 && CountOwnPositions() >= MaxPositions) return;

   //--- rollover filter: the bar that contains the daily rollover has OHLC
   //    polluted by the bid spread widening -> fake extremes.
   datetime sigOpen = iTime(_Symbol, PERIOD_CURRENT, 1);
   if(SkipRollover && BarHitsRollover(sigOpen)) return;

   //--- spread filter
   if(MaxSpreadPips > 0.0)
     {
      double a = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double b = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(a <= 0.0 || b <= 0.0) return;
      if((a - b) / g_pip > MaxSpreadPips) return;
     }

   double cl  = iClose(_Symbol, PERIOD_CURRENT, 1);
   double pos = (cl - g_ll) / g_rng;    // 0 = range low, 1 = range high

   //--- optional take profit is placed inside the range, not at a fixed distance
   if(pos <= Threshold)
      OpenTrade(ORDER_TYPE_BUY,  UseRangeTP ? g_ll + TPRangeFraction * g_rng : 0.0);
   else if(pos >= 1.0 - Threshold)
      OpenTrade(ORDER_TYPE_SELL, UseRangeTP ? g_hh - TPRangeFraction * g_rng : 0.0);
  }

//+------------------------------------------------------------------+
//| Compute the lot size according to the selected mode              |
//+------------------------------------------------------------------+
double CalcLots()
  {
   double lots = FixedLots;

   //--- percent mode: 1% of a 10,000 balance gives 0.10 lots
   if(LotMode == LOT_PERCENT)
     {
      double balance = AccountInfoDouble(ACCOUNT_BALANCE);
      lots = balance * (BalancePercent / 100.0) / 1000.0;
     }

   //--- normalize to the symbol's volume constraints
   double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   //--- round down to a valid step, then clamp between min and max
   if(stepLot > 0.0)
      lots = MathFloor(lots / stepLot) * stepLot;
   lots = MathMax(minLot, MathMin(maxLot, lots));

   return lots;
  }

//+------------------------------------------------------------------+
//| Check that there is enough free margin for the trade             |
//+------------------------------------------------------------------+
bool EnoughMargin(ENUM_ORDER_TYPE type, double lots, double price)
  {
   double margin = 0.0;
   if(!OrderCalcMargin(type, _Symbol, lots, price, margin))
      return false;                     // cannot calculate: play it safe
   return (AccountInfoDouble(ACCOUNT_MARGIN_FREE) >= margin);
  }

//+------------------------------------------------------------------+
//| Open a market position; tpPrice = 0 means no take profit         |
//+------------------------------------------------------------------+
void OpenTrade(ENUM_ORDER_TYPE type, double tpPrice)
  {
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   if(ask <= 0.0 || bid <= 0.0) return;

   double lots = CalcLots();
   if(lots <= 0.0) return;

   int    dg   = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   double dist = StopLossPips * g_pip;

   //--- respect the broker's minimum stop distance
   double stopsLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) * _Point;
   if(dist < stopsLevel) dist = stopsLevel;

   double price = (type == ORDER_TYPE_BUY) ? ask : bid;
   if(!EnoughMargin(type, lots, price))
     {
      Print("Marea EA: not enough free margin for ", DoubleToString(lots, 2),
            " lots, trade skipped.");
      return;
     }

   //--- the TP is dropped (left at 0) if it is too close to the current price
   double sl, tp = 0.0;
   bool ok;
   if(type == ORDER_TYPE_BUY)
     {
      sl = NormalizeDouble(ask - dist, dg);
      if(tpPrice > 0.0 && tpPrice >= ask + stopsLevel)
         tp = NormalizeDouble(tpPrice, dg);
      ok = trade.Buy(lots, _Symbol, 0.0, sl, tp, TradeComment);
     }
   else
     {
      sl = NormalizeDouble(bid + dist, dg);
      if(tpPrice > 0.0 && tpPrice <= bid - stopsLevel)
         tp = NormalizeDouble(tpPrice, dg);
      ok = trade.Sell(lots, _Symbol, 0.0, sl, tp, TradeComment);
     }

   if(!ok)
      Print("Marea EA: order failed, retcode=", trade.ResultRetcode(),
            " (", trade.ResultRetcodeDescription(), ")");
  }

//+------------------------------------------------------------------+
//| How many positions this EA currently has open on this symbol     |
//+------------------------------------------------------------------+
int CountOwnPositions()
  {
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(!PositionSelectByTicket(tk)) continue;
      if(PositionGetInteger(POSITION_MAGIC) == (long)MagicNumber &&
         PositionGetString(POSITION_SYMBOL) == _Symbol) c++;
     }
   return c;
  }

//+------------------------------------------------------------------+
//|                          CHART UI                                |
//+------------------------------------------------------------------+
//  From here down it is only display: the info panel in the corner
//  and the four horizontal lines (range high/low and the two entry
//  zones). Removing this part would not change a single trade.
//+------------------------------------------------------------------+
//| Y offset of a panel text line                                    |
//+------------------------------------------------------------------+
int PanelLineY(int line)
  {
   int y = PanelY + 14 + line * 22;
   if(line > 0) y += 8;                 // gap after the title row
   return y;
  }

//+------------------------------------------------------------------+
//| True when the EA is actually allowed to trade                    |
//+------------------------------------------------------------------+
//  All four switches must be on: terminal, EA properties, account
//  and account-side expert permission.
//+------------------------------------------------------------------+
bool AlgoTradingOn()
  {
   return TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) &&
          MQLInfoInteger(MQL_TRADE_ALLOWED) &&
          AccountInfoInteger(ACCOUNT_TRADE_ALLOWED) &&
          AccountInfoInteger(ACCOUNT_TRADE_EXPERT);
  }

//+------------------------------------------------------------------+
//| Build the panel once: background box + one label pair per line   |
//+------------------------------------------------------------------+
void CreatePanel()
  {
   string bg = PFX + "bg";
   ObjectCreate(0, bg, OBJ_RECTANGLE_LABEL, 0, 0, 0);
   ObjectSetInteger(0, bg, OBJPROP_CORNER,       CORNER_LEFT_UPPER);
   ObjectSetInteger(0, bg, OBJPROP_XDISTANCE,    PanelX);
   ObjectSetInteger(0, bg, OBJPROP_YDISTANCE,    PanelY);
   ObjectSetInteger(0, bg, OBJPROP_XSIZE,        246);
   ObjectSetInteger(0, bg, OBJPROP_YSIZE,        36 + PANEL_LINES * 22);
   ObjectSetInteger(0, bg, OBJPROP_BGCOLOR,      PanelBGColor);
   ObjectSetInteger(0, bg, OBJPROP_BORDER_TYPE,  BORDER_FLAT);
   ObjectSetInteger(0, bg, OBJPROP_COLOR,        clrDimGray);
   ObjectSetInteger(0, bg, OBJPROP_BACK,         false);
   ObjectSetInteger(0, bg, OBJPROP_SELECTABLE,   false);
   ObjectSetInteger(0, bg, OBJPROP_HIDDEN,       true);

   //--- each line is two labels: the caption on the left, the value on the right
   for(int i = 0; i < PANEL_LINES; i++)
     {
      //--- left column: labels
      string nm = PFX + "ln" + IntegerToString(i);
      ObjectCreate(0, nm, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, nm, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
      ObjectSetInteger(0, nm, OBJPROP_ANCHOR,     ANCHOR_LEFT_UPPER);
      ObjectSetInteger(0, nm, OBJPROP_XDISTANCE,  PanelX + 12);
      ObjectSetInteger(0, nm, OBJPROP_YDISTANCE,  PanelLineY(i));
      ObjectSetInteger(0, nm, OBJPROP_COLOR,      PanelTextColor);
      ObjectSetInteger(0, nm, OBJPROP_FONTSIZE,   (i == 0 ? 12 : 10));
      ObjectSetString (0, nm, OBJPROP_FONT,       (i == 0 ? "Arial Black" : "Arial"));
      ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);

      //--- right column: values, right-aligned to the panel edge
      string vn = PFX + "val" + IntegerToString(i);
      ObjectCreate(0, vn, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, vn, OBJPROP_CORNER,     CORNER_LEFT_UPPER);
      ObjectSetInteger(0, vn, OBJPROP_ANCHOR,     ANCHOR_RIGHT_UPPER);
      ObjectSetInteger(0, vn, OBJPROP_XDISTANCE,  PanelX + 246 - 12);
      ObjectSetInteger(0, vn, OBJPROP_YDISTANCE,  PanelLineY(i));
      ObjectSetInteger(0, vn, OBJPROP_COLOR,      PanelTextColor);
      ObjectSetInteger(0, vn, OBJPROP_FONTSIZE,   (i == 0 ? 12 : 10));
      ObjectSetString (0, vn, OBJPROP_FONT,       (i == 0 ? "Arial Black" : "Arial"));
      ObjectSetInteger(0, vn, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, vn, OBJPROP_HIDDEN,     true);
     }
  }

//+------------------------------------------------------------------+
//| Small helpers to write into an existing panel line                |
//+------------------------------------------------------------------+
void SetPanelLine(int line, string text)
  {
   ObjectSetString(0, PFX + "ln" + IntegerToString(line), OBJPROP_TEXT, text);
  }

//+------------------------------------------------------------------+
void SetPanelValue(int line, string text)
  {
   ObjectSetString(0, PFX + "val" + IntegerToString(line), OBJPROP_TEXT, text);
  }

//+------------------------------------------------------------------+
void SetPanelValueColor(int line, color clr)
  {
   ObjectSetInteger(0, PFX + "val" + IntegerToString(line), OBJPROP_COLOR, clr);
  }

//+------------------------------------------------------------------+
//| Server-time start of the current day / month                     |
//+------------------------------------------------------------------+
datetime DayStart()
  {
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   t.hour = 0; t.min = 0; t.sec = 0;
   return StructToTime(t);
  }

datetime MonthStart()
  {
   MqlDateTime t;
   TimeToStruct(TimeCurrent(), t);
   t.day = 1; t.hour = 0; t.min = 0; t.sec = 0;
   return StructToTime(t);
  }

//+------------------------------------------------------------------+
//| Realized P/L (incl. commissions and swap) of this EA since 'from'|
//+------------------------------------------------------------------+
double ClosedProfitSince(datetime from)
  {
   double p = 0.0;
   //--- +60 seconds so a deal closed right now is included
   if(!HistorySelect(from, TimeCurrent() + 60)) return 0.0;

   int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
     {
      ulong tk = HistoryDealGetTicket(i);
      if(tk == 0) continue;
      if(HistoryDealGetInteger(tk, DEAL_MAGIC) != (long)MagicNumber) continue;
      if(HistoryDealGetString(tk, DEAL_SYMBOL) != _Symbol) continue;
      p += HistoryDealGetDouble(tk, DEAL_PROFIT)
         + HistoryDealGetDouble(tk, DEAL_COMMISSION)
         + HistoryDealGetDouble(tk, DEAL_SWAP);
     }
   return p;
  }

//+------------------------------------------------------------------+
//| Floating P/L of this EA's open positions                         |
//+------------------------------------------------------------------+
double FloatingProfit()
  {
   double p = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(!PositionSelectByTicket(tk)) continue;
      if(PositionGetInteger(POSITION_MAGIC) != (long)MagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return p;
  }

//+------------------------------------------------------------------+
//| Fill the panel with the current numbers (called once per second) |
//+------------------------------------------------------------------+
void UpdatePanel()
  {
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   //--- title (left) + trading status (right, colored)
   bool on = AlgoTradingOn();
   SetPanelLine (0, "Marea EA v1.5");
   SetPanelValue(0, on ? "ON" : "OFF");
   SetPanelValueColor(0, on ? clrLimeGreen : clrOrangeRed);

   SetPanelLine (1, "Symbol :");
   SetPanelValue(1, _Symbol + "  " + TimeframeName());

   SetPanelLine (2, "Server :");
   datetime srv = TimeTradeServer();          // runs even without incoming ticks
   if(srv == 0) srv = TimeCurrent();
   SetPanelValue(2, TimeToString(srv, TIME_DATE | TIME_SECONDS));

   SetPanelLine (3, "Positions :");
   string posVal = IntegerToString(CountOwnPositions());
   if(MaxPositions > 0) posVal += " / " + IntegerToString(MaxPositions);
   SetPanelValue(3, posVal);

   //--- where price sits inside the range right now, 0% = low, 100% = high
   SetPanelLine (4, "Range pos :");
   SetPanelValue(4, (g_rng > 0.0 && bid > 0.0)
                    ? StringFormat("%.0f%%", 100.0 * (bid - g_ll) / g_rng)
                    : "--");

   SetPanelLine (5, "Spread :");
   SetPanelValue(5, (ask > 0.0 && bid > 0.0)
                    ? StringFormat("%.1f pips", (ask - bid) / g_pip)
                    : "--");

   SetPanelLine (6, SkipRollover ? "Rollover hour :" : "Rollover filter :");
   SetPanelValue(6, SkipRollover
                    ? IntegerToString(RolloverHourAt(TimeCurrent()))
                    : "off");

   SetPanelLine (7, "Range :");
   SetPanelValue(7, g_rng > 0.0 ? StringFormat("%.1f pips", g_rng / g_pip) : "--");

   //--- daily / monthly P/L (realized + floating), refreshed once per second
   //    scanning the deal history is slow, so the result is cached
   static uint   lastCalc   = 0;
   static double dayProfit  = 0.0;
   static double monProfit  = 0.0;
   uint now = GetTickCount();
   if(now - lastCalc > 1000 || lastCalc == 0)
     {
      lastCalc  = now;
      double fl = FloatingProfit();
      dayProfit = ClosedProfitSince(DayStart())   + fl;
      monProfit = ClosedProfitSince(MonthStart()) + fl;
     }

   string cur = AccountInfoString(ACCOUNT_CURRENCY);
   SetPanelLine (8, "Today P/L :");
   SetPanelValue(8, StringFormat("%+.2f %s", dayProfit, cur));
   SetPanelValueColor(8, dayProfit >= 0.0 ? clrLimeGreen : clrOrangeRed);

   SetPanelLine (9, "Month P/L :");
   SetPanelValue(9, StringFormat("%+.2f %s", monProfit, cur));
   SetPanelValueColor(9, monProfit >= 0.0 ? clrLimeGreen : clrOrangeRed);

   ChartRedraw();
  }

//+------------------------------------------------------------------+
//| Horizontal line helper                                           |
//+------------------------------------------------------------------+
//  Creates the line the first time, then just moves it.
//+------------------------------------------------------------------+
void SetHLine(string name, double price, color clr, ENUM_LINE_STYLE style, int width)
  {
   string nm = PFX + name;
   if(ObjectFind(0, nm) < 0)
     {
      ObjectCreate(0, nm, OBJ_HLINE, 0, 0, price);
      ObjectSetInteger(0, nm, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, nm, OBJPROP_HIDDEN,     true);
      ObjectSetInteger(0, nm, OBJPROP_BACK,       true);
     }
   ObjectSetDouble (0, nm, OBJPROP_PRICE, price);
   ObjectSetInteger(0, nm, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, nm, OBJPROP_STYLE, style);
   ObjectSetInteger(0, nm, OBJPROP_WIDTH, width);
  }

//+------------------------------------------------------------------+
//| Draw the range: solid lines on high/low, dotted lines where the  |
//| entry zones start.                                               |
//+------------------------------------------------------------------+
void UpdateRangeLines()
  {
   if(g_rng <= 0.0) return;
   SetHLine("rangeHigh", g_hh,                          RangeLineColor, STYLE_SOLID, 2);
   SetHLine("rangeLow",  g_ll,                          RangeLineColor, STYLE_SOLID, 2);
   SetHLine("sellZone",  g_hh - Threshold * g_rng,      EntryZoneColor, STYLE_DOT,   1);
   SetHLine("buyZone",   g_ll + Threshold * g_rng,      EntryZoneColor, STYLE_DOT,   1);
   ChartRedraw();
  }
//+------------------------------------------------------------------+
