//+------------------------------------------------------------------+
//|                                              TrendPullback37.mq5 |
//|  黄金(XAUUSD)趋势回调 EA：37% 回调顺势入场，每 50 pip 同手数加仓， |
//|  45% 回调整组硬止损。唯一依据：ARCHITECTURE.md v1.0               |
//|                                                                  |
//|  硬性底线（第 2 节）：                                            |
//|   R1 不马丁：同一波段内每单手数 = g_wave.lot，绝不重算/倍增       |
//|   R2 每个开仓请求必带服务器端 SL；SL 不合法则不下单               |
//|   R3 加仓只发生在入场价与止损价之间，数量被止损价截断             |
//|   R4 InpAllowRealAccount=false 时真实账户 OnInit 返回 INIT_FAILED |
//|   R5 只读写 TP37_ 前缀的 GlobalVariables / 日志文件 / 图表对象    |
//+------------------------------------------------------------------+
#property copyright "TrendPullback37"
#property version   "1.00"
#property description "Trend pullback (37% entry, 50-pip add-ons, 45% hard stop) for XAUUSD"

#include <Trade\Trade.mqh>

enum ENUM_SWING_MODE      { SWING_FRACTAL = 0, SWING_ZIGZAG = 1 };
enum ENUM_TRADE_DIR       { DIR_BOTH = 0, DIR_LONG_ONLY = 1, DIR_SHORT_ONLY = 2 };
enum ENUM_LOT_PER_EQUITY  { LPE_100 = 100, LPE_200 = 200, LPE_300 = 300, LPE_400 = 400, LPE_1000 = 1000 };
enum ENUM_TP_MODE         { TP_NONE = 0, TP_FIXED_PIPS = 1, TP_R_MULTIPLE = 2, TP_SWING_EXTREME = 3,
                            TP_FIB_1272 = 4, TP_FIB_1618 = 5, TP_TRAILING = 6 };
enum ENUM_LOG_LEVEL       { LOG_ERROR = 0, LOG_INFO = 1, LOG_DEBUG = 2 };
enum ENUM_EA_STATE        { ST_SCAN = 0, ST_WAVE_WAITING = 1, ST_IN_POSITION = 2 };
enum ENUM_WAVE_END_REASON { END_NONE = 0, END_STOPPED = 1, END_TAKE_PROFIT = 2, END_TRAIL = 3,
                            END_GAP_PAST_STOP = 4, END_MISSED_ENTRY = 5, END_TOUCHED_BEFORE_START = 6,
                            END_EXPIRED = 7, END_DAILY_LOSS = 8, END_WEEKEND = 9, END_RISK_SKIP = 10,
                            END_SL_TOO_CLOSE = 11, END_MANUAL = 12 };
//--- inputs (generated from the parameter table in section 4; keep identical)

input group "1 基础与安全"
input long InpMagic = 20260707;
input string InpOrderComment = "TP37";
input ENUM_TIMEFRAMES InpTimeframe = PERIOD_H1;
input ENUM_TRADE_DIR InpDirectionMode = DIR_BOTH;
input bool InpAllowRealAccount = false;
input bool InpRunSelfTest = false;

input group "2 趋势识别"
input ENUM_SWING_MODE InpSwingMode = SWING_FRACTAL;
input int InpFractalBars = 3;
input double InpZigZagATRMult = 1.5;
input int InpLookbackBars = 500;
input int InpMaxLegBars = 300;
input int InpATRPeriod = 14;
input int InpADXPeriod = 14;
input double InpMinRangeATR = 3.0;
input double InpMinADX = 25.0;
input bool InpRequireDIAgree = true;
input int InpWaveMaxAgeBars = 120;

input group "3 入场与加仓"
input double InpEntryRetracePct = 37.0;
input double InpStopRetracePct = 45.0;
input double InpLateEntryMaxPct = 40.0;
input double InpStopBufferPips = 0.0;
input double InpPipSize = 0.10;
input double InpAddStepPips = 50.0;
input int InpMaxAdds = 0;
input double InpMinAddToStopPips = 5.0;
input double InpMinSLDistancePips = 30.0;

input group "4 手数与风险"
input ENUM_LOT_PER_EQUITY InpLotPerEquity = LPE_100;
input double InpFixedLot = 0.0;
input double InpMaxLot = 5.0;
input double InpMaxWaveRiskPct = 10.0;
input double InpMinMarginLevelPct = 300.0;

input group "5 止盈"
input ENUM_TP_MODE InpTPMode = TP_SWING_EXTREME;
input double InpTPFixedPips = 100.0;
input double InpTPRMultiple = 1.5;
input double InpTrailStartPips = 100.0;
input double InpTrailDistPips = 50.0;
input bool InpUseServerTP = true;

input group "6 保护"
input int InpMaxSpreadPoints = 50;
input int InpSlippagePoints = 30;
input int InpMaxOrderRetries = 3;
input double InpMaxDailyLossPct = 15.0;
input bool InpDailyLossCloseAll = true;
input int InpMaxOpenPositions = 10;
input bool InpUseNewsFilter = false;
input string InpNewsWindows = "";
input bool InpUseSessionFilter = false;
input int InpSessionStartHour = 1;
input int InpSessionEndHour = 23;
input int InpNoEntryFridayHour = 22;
input bool InpCloseBeforeWeekend = false;
input int InpWeekendCloseHour = 22;

input group "7 状态、日志与图表"
input ENUM_LOG_LEVEL InpLogLevel = LOG_INFO;
input bool InpLogToFile = true;
input bool InpStateUseGV = true;
input bool InpDrawChart = true;
input bool InpShowPanel = true;
input color InpColorSwing = clrDodgerBlue;
input color InpColorEntry = clrLimeGreen;
input color InpColorStop = clrRed;

//+------------------------------------------------------------------+
//| 结构体与全局变量（第 5.2 节）                                    |
//+------------------------------------------------------------------+
struct SPivot { datetime time; double price; int shift; };   // shift = 扫描时该K线的下标

struct SWave
{
   bool      valid;            // 是否存在一个锁定的波段
   ulong     id;               // 波段序号（单调递增，GV 持久化）
   int       dir;              // +1 上涨波段(做多) / -1 下跌波段(做空)
   double    startPrice;  datetime startTime;
   double    endPrice;    datetime endTime;      // 终点随新高/新低更新，入场后冻结
   double    range;                              // abs(end-start)
   double    atrAtEnd;    double adxAtEnd;  double strengthATR;
   double    plusDI;      double minusDI;                // 终点那根K线的 +DI / -DI
   double    entryLevel;  double stopLevel;      // 由 end/range 计算；入场后冻结
   datetime  lockedTime;                         // 锁定时间
   // --- 入场后字段 ---
   bool      entered;
   double    lot;                                // 第一单锁定的手数，整个波段不变
   int       maxOrders;                          // 风险上限允许的最大订单数（含第一单）
   double    entry1Price;                        // 第一单实际成交价
   int       ordersOpened;                       // 已开订单数（含第一单）
   int       addK;                               // 已使用的加仓网格序号（第1次加仓 = 1）
   bool      trailActive;  double trailSL;       // 移动止损状态
   datetime  enteredTime;
};

ENUM_EA_STATE g_state;
SWave         g_wave;
datetime      g_boundaryUp, g_boundaryDown;       // 同方向新波段的起点必须晚于该时间（避免重复使用已作废/已完成波段）
datetime      g_lastBarTime;                      // 新K线检测
bool          g_closing;                          // 正在整组平仓（残留重试中），期间禁止开仓/加仓
bool          g_haltedToday;  int g_dayKey;  double g_dayStartEquity;
CTrade        g_trade;
int           g_hATR, g_hADX;                     // 指标句柄
double        g_pip, g_tickValuePerUsdPerLot;     // OnInit 计算

//--- 以下为文档未列出、实现所需的辅助全局变量
ulong         g_nextWaveId;                       // 下一个波段序号
bool          g_safeMode;                         // safe-mode：采纳了持仓但没有波段几何（禁止加仓）
bool          g_readOnly;                         // 只读：持仓方向混乱，需人工处理
bool          g_initOK;                           // OnInit 是否完整成功（失败时 OnDeinit 不得覆盖已存状态）
bool          g_isHedging, g_isTester;
bool          g_drawEnabled, g_panelEnabled, g_fileLogEnabled;
double        g_volStep, g_volMin, g_volMax;      // 品种手数规格
MqlTick       g_tick;                             // 最近一次有效报价
bool          g_tickValid;
double        g_lastFillPrice;                    // Trade_Open 最近一次成交价
double        g_bufATR[], g_bufADX[], g_bufPDI[], g_bufMDI[];   // 扫描用指标缓冲（series）
datetime      g_newsFrom[], g_newsTo[];           // 新闻暂停窗口
ENUM_WAVE_END_REASON g_lastEndReason;             // 最近一次波段结束原因（面板显示）
ENUM_WAVE_END_REASON g_closeReason;               // 整组平仓进行中的原因（残留重试用）
string        g_closeMsg;
datetime      g_nextCloseRetry, g_nextOpenAttempt, g_nextScanRetry;
datetime      g_lastExtLogBar, g_lastExtFlush, g_lastPanelTime, g_lastTPSync;
bool          g_scanDataOK;                       // 上次扫描的数据是否就绪（未就绪则不等新K线，稍后重试）
bool          g_waveDirty;                        // 终点已被实时价延伸、尚未持久化/重画
int           g_lastPosCount;
double        g_lastAvg, g_lastVol, g_lastGroupTP;       // 最近一次整组均价/手数/止盈价（持仓消失后写日志用）
string        g_thrKeys[];  datetime g_thrTimes[];   // 日志节流表
string        g_logFileName;

//+------------------------------------------------------------------+
//| 前向声明（第 7 节规定的函数，签名保持一致）                      |
//+------------------------------------------------------------------+
// Logger
void   Log_Write(const ENUM_LOG_LEVEL lvl, const string tag, const string msg);
void   Log_Throttled(const ENUM_LOG_LEVEL lvl, const string key, const string msg, const int seconds);
// StateStore
string Store_Key(const string name);
void   Store_SaveAll();
bool   Store_LoadAll();
bool   Store_RecoverFromPositions();
void   Store_Clear();
// TradeExec
bool   Trade_Open(const int dir, const double lot, const double sl, const double tp, const string comment);
bool   Trade_Close(const ulong ticket);
bool   Trade_ModifySLTP(const ulong ticket, const double sl, const double tp);
bool   Trade_IsRetryable(const uint retcode);
// SwingTracker
double Wave_RetracePct(const SWave &w, const double price);
void   Wave_Recompute(SWave &w);
bool   Wave_ExtendEnd(SWave &w, const double bid, string &msg);
bool   Wave_CheckInvalidation(SWave &w, ENUM_WAVE_END_REASON &reason, string &msg);
void   Wave_Lock(const SWave &cand);
void   Wave_End(const ENUM_WAVE_END_REASON reason, const string msg);
double Wave_EntryRef(const SWave &w);
double Wave_StopRef(const SWave &w);
// TrendScanner
bool   Scan_FindStrongWave(SWave &out, string &whyNot);
bool   Scan_BuildCandidate(const int dir, const MqlRates &rates[], SWave &cand, string &whyNot);
int    Scan_GetPivots(const bool low, const MqlRates &rates[], const int count, SPivot &pivots[]);
int    Scan_PivotsFractal(const bool low, const MqlRates &rates[], const int count, SPivot &pivots[]);
int    Scan_PivotsZigZag(const bool low, const MqlRates &rates[], const int count, SPivot &pivots[]);
bool   Scan_IsStrong(SWave &w, string &whyNot);
// PositionSizer
double Size_ComputeLot(const SWave &w, const double firstPrice, int &maxOrdersAllowed);
double Size_RawLotByEquity();
double Size_NormalizeVolume(const double lots);
double Size_WorstCaseLoss(const SWave &w, const double firstPrice, const double lot, const int maxOrders);
int    Size_PlannedOrders(const SWave &w, const double firstPrice);
double Size_UsdPerLotPerDollar();
// RiskGuard
bool   Guard_SpreadOK();
bool   Guard_SessionOK();
bool   Guard_FridayOK();
bool   Guard_NewsOK();
bool   Guard_MarginOK(const int dir, const double lot, const double price);
void   Guard_DailyCheck();
bool   Guard_WeekendCheck();
bool   Guard_ParseNewsWindows(const string s, datetime &from[], datetime &to[]);
// EntryManager
bool   Entry_TryOpenFirst();
bool   Entry_CheckGuards(const bool isAdd, string &why);
bool   Entry_ValidateStop(const SWave &w, const double entryPrice, string &why);
// AddOnManager
void   Add_Manage();
double Add_NextLevel(const SWave &w);
// ExitManager
void   Exit_Manage();
bool   Exit_ComputeGroupTP(const SWave &w, double &tpPrice);
void   Exit_SyncGroupTP();
void   Exit_UpdateTrailing(SWave &w);
bool   Exit_CloseAll(const ENUM_WAVE_END_REASON reason, const string msg);
void   Exit_OnPositionsGone();
void   Group_Stats(double &avg, double &volume, double &floating, int &count);
// ChartDrawer
void   Draw_Wave(const SWave &w);
void   Draw_MarkWaveEnded(const SWave &w, const ENUM_WAVE_END_REASON r);
void   Draw_Panel();
void   Draw_Clear(const bool all);
// SelfTest
bool   SelfTest_All();
// 辅助函数（文档未列出，实现所需）
string Log_LevelName(const ENUM_LOG_LEVEL lvl);
void Log_Emit(const string lvlName, const string tag, const string msg);
void Log_Warn(const string tag, const string msg);
string Util_P(const double price);
string Util_D(const double v, const int dg);
string Util_I(const long v);
string Util_T(const datetime t);
string Util_DirName(const int dir);
bool Util_RefreshTick();
double Util_SpreadPrice();
double Util_MinStopDist();
int Util_StepDigits(const double step);
int Util_DayKey(const datetime t);
bool Util_DirAllowed(const int dir);
bool Util_TradeAllowed();
bool Util_EnvOK();
bool Util_ParseUInt(const string s, int &value);
bool Util_ParseDate(const string s, datetime &dayStart);
bool Util_ParseHHMM(const string s, int &minutes);
void Store_Set(const string name, const double v);
double Store_Get(const string name, const double def);
int Pos_Collect(ulong &tickets[]);
void Hist_Summary(const datetime fromTime, double &pnl, double &lastOutPrice, ENUM_DEAL_REASON &lastReason, bool &foundOut);
double Wave_RetracePct_Pure(const int dir, const double endPrice, const double range, const double price);
void Wave_Recompute_Pure(const int dir, const double startPrice, const double endPrice, const double entryPct, const double stopPct, const double bufferPips, const double pip, const int dg, double &range, double &entryLevel, double &stopLevel);
double Size_RawLotByEquity_Pure(const double equity, const double lpe);
double Size_NormalizeVolume_Pure(const double lots, const double step, const double vmin, const double vmax, const bool clampMin);
double Size_VolMax();
double Size_NormalizeVolume_NoMinClamp(const double lots);
int Size_PlannedOrders_Pure(const int dir, const double firstPrice, const double stopLevel, const double stepPrice, const double minAddToStop, const int maxAdds, const int maxOpenPositions);
double Size_WorstCaseLoss_Pure(const int dir, const double firstPrice, const double stopLevel, const double lot, const int maxOrders, const double stepPrice, const double usdPerLotPerDollar, const double spreadPrice);
double Size_ComputeLot_Pure(const int dir, const double firstPrice, const double stopLevel, const double lotIn, const int planned, const double equity, const double capPct, const double stepPrice, const double usdPerLotPerDollar, const double spreadPrice, const double volStep, const double volMin, const double volMax, int &maxOrdersAllowed, double &worstOut);
double Size_PreviewLot(const SWave &w, const double firstPrice);
bool Guard_ParseNewsSegment(const string seg, datetime &tFrom, datetime &tTo);
double Add_NextLevel_Pure(const int dir, const double entry1Price, const int addK, const double stepPrice);
bool Exit_ComputeTP_Pure(const ENUM_TP_MODE mode, const int dir, const double avg, const double stopLevel, const double startPrice, const double endPrice, const double range, const double fixedPips, const double rMult, const double pip, const int dg, double &tpPrice);
void Exit_EnsureStops(const SWave &w);
string Draw_Prefix(const ulong id);
void Draw_Line(const string name, const datetime t1, const double p1, const datetime t2, const double p2, const color clr, const int width, const ENUM_LINE_STYLE style, const bool ray, const string text);
void Draw_Text(const string name, const datetime t, const double p, const string text, const color clr);
void Draw_Arrow(const SWave &w, const int orderNo, const double price);
void Draw_TPLine(const SWave &w, const double tp);
bool ST_Near(const double a, const double b, const double tol);
void ST_Report(const string name, const bool cond, const string detail, int &passed, int &total);
bool Init_Fail(const string what);
bool Init_ValidateInputs();
void Init_ResetGlobals();
void Tick_Panel();

//+------------------------------------------------------------------+
//| Logger：分级日志（终端 + Common 文件夹日志文件）                 |
//+------------------------------------------------------------------+
string Log_LevelName(const ENUM_LOG_LEVEL lvl)
{
   if(lvl == LOG_ERROR) return "ERROR";
   if(lvl == LOG_INFO)  return "INFO";
   return "DEBUG";
}

// 实际输出一行：[TP37][级别][服务器时间][W波段号][标签] 内容
void Log_Emit(const string lvlName, const string tag, const string msg)
{
   string waveTag = "W-";
   if(g_wave.valid) waveTag = "W" + IntegerToString((long)g_wave.id);
   string line = "[TP37][" + lvlName + "][" + TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + "][" + waveTag + "][" + tag + "] " + msg;
   Print(line);
   if(!g_fileLogEnabled) return;
   // 追加写入；FILE_ANSI 配合 CP_UTF8 代码页，保证中文在任何系统区域设置下不乱码
   int h = FileOpen(g_logFileName, FILE_WRITE | FILE_READ | FILE_TXT | FILE_COMMON | FILE_ANSI, '\t', CP_UTF8);
   if(h == INVALID_HANDLE) return;
   FileSeek(h, 0, SEEK_END);
   FileWrite(h, line);
   FileClose(h);
}

void Log_Write(const ENUM_LOG_LEVEL lvl, const string tag, const string msg)
{
   if((int)lvl > (int)InpLogLevel) return;
   Log_Emit(Log_LevelName(lvl), tag, msg);
}

// WARN：ENUM_LOG_LEVEL 没有 WARN 档。选择：WARN 与 ERROR 同级过滤（任何日志级别都输出），级别名显示为 WARN
void Log_Warn(const string tag, const string msg)
{
   Log_Emit("WARN", tag, msg);
}

// 同 key 在 seconds 秒内只打印一次。key 形如 "GUARD:点差过大" 时，冒号前为标签
void Log_Throttled(const ENUM_LOG_LEVEL lvl, const string key, const string msg, const int seconds)
{
   if((int)lvl > (int)InpLogLevel) return;
   datetime now = TimeCurrent();
   int n = ArraySize(g_thrKeys);
   int idx = -1;
   for(int i = 0; i < n; i++)
   {
      if(g_thrKeys[i] == key) { idx = i; break; }
   }
   if(idx >= 0)
   {
      if((long)(now - g_thrTimes[idx]) < (long)seconds) return;
      g_thrTimes[idx] = now;
   }
   else
   {
      if(n >= 64) { ArrayResize(g_thrKeys, 0); ArrayResize(g_thrTimes, 0); n = 0; }
      ArrayResize(g_thrKeys, n + 1);
      ArrayResize(g_thrTimes, n + 1);
      g_thrKeys[n] = key;
      g_thrTimes[n] = now;
   }
   string tag = key;
   int p = StringFind(key, ":");
   if(p > 0) tag = StringSubstr(key, 0, p);
   Log_Write(lvl, tag, msg);
}

//+------------------------------------------------------------------+
//| 通用工具                                                         |
//+------------------------------------------------------------------+
string Util_P(const double price)              { return DoubleToString(price, _Digits); }
string Util_D(const double v, const int dg)    { return DoubleToString(v, dg); }
string Util_I(const long v)                    { return IntegerToString(v); }
string Util_T(const datetime t)                { return TimeToString(t, TIME_DATE | TIME_MINUTES); }
string Util_DirName(const int dir)             { return (dir > 0) ? "UP" : "DOWN"; }

// 刷新报价；失败或价格无效返回 false
bool Util_RefreshTick()
{
   MqlTick t;
   ZeroMemory(t);
   if(!SymbolInfoTick(_Symbol, t) || t.bid <= 0.0 || t.ask <= 0.0)
   {
      g_tickValid = false;
      return false;
   }
   g_tick = t;
   g_tickValid = true;
   return true;
}

double Util_SpreadPrice()
{
   if(!g_tickValid) return 0.0;
   return MathMax(0.0, g_tick.ask - g_tick.bid);
}

// 经纪商最小止损距离（价格单位）= (STOPS_LEVEL + FREEZE_LEVEL) * _Point
double Util_MinStopDist()
{
   long lv = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL) + SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   return (double)lv * _Point;
}

// 手数步长的小数位数（0.01 → 2）
int Util_StepDigits(const double step)
{
   int d = 0;
   double s = step;
   while(d < 8 && MathAbs(s - MathRound(s)) > 1e-9)
   {
      s *= 10.0;
      d++;
   }
   return d;
}

int Util_DayKey(const datetime t)
{
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return dt.year * 10000 + dt.mon * 100 + dt.day;
}

bool Util_DirAllowed(const int dir)
{
   if(InpDirectionMode == DIR_LONG_ONLY  && dir < 0) return false;
   if(InpDirectionMode == DIR_SHORT_ONLY && dir > 0) return false;
   return true;
}

// 终端与本 EA 是否允许自动交易（测试器内恒为 true）
bool Util_TradeAllowed()
{
   if(g_isTester) return true;
   if(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) == 0) return false;
   if(MQLInfoInteger(MQL_TRADE_ALLOWED) == 0) return false;
   return true;
}

// 交易环境（连接 + 自动交易许可）
bool Util_EnvOK()
{
   if(g_isTester) return true;
   if(TerminalInfoInteger(TERMINAL_CONNECTED) == 0) return false;
   return Util_TradeAllowed();
}

// 纯数字字符串 → 非负整数；含非数字字符则失败
bool Util_ParseUInt(const string s, int &value)
{
   value = 0;
   int len = StringLen(s);
   if(len < 1 || len > 9) return false;
   for(int i = 0; i < len; i++)
   {
      ushort c = StringGetCharacter(s, i);
      if(c < '0' || c > '9') return false;
   }
   value = (int)StringToInteger(s);
   return true;
}

// "yyyy.mm.dd" → 当日 00:00
bool Util_ParseDate(const string s, datetime &dayStart)
{
   dayStart = 0;
   string parts[];
   if(StringSplit(s, '.', parts) != 3) return false;
   int y = 0, mo = 0, d = 0;
   if(!Util_ParseUInt(parts[0], y) || !Util_ParseUInt(parts[1], mo) || !Util_ParseUInt(parts[2], d)) return false;
   if(y < 1971 || y > 2999 || mo < 1 || mo > 12 || d < 1 || d > 31) return false;
   MqlDateTime dt;
   ZeroMemory(dt);
   dt.year = y;
   dt.mon = mo;
   dt.day = d;
   datetime t = StructToTime(dt);
   MqlDateTime chk;
   TimeToStruct(t, chk);
   if(chk.year != y || chk.mon != mo || chk.day != d) return false;   // 例如 2 月 31 日
   dayStart = t;
   return true;
}

// "HH:MM" → 当日分钟数
bool Util_ParseHHMM(const string s, int &minutes)
{
   minutes = 0;
   string parts[];
   if(StringSplit(s, ':', parts) != 2) return false;
   int h = 0, m = 0;
   if(!Util_ParseUInt(parts[0], h) || !Util_ParseUInt(parts[1], m)) return false;
   if(h > 23 || m > 59) return false;
   minutes = h * 60 + m;
   return true;
}

//+------------------------------------------------------------------+
//| StateStore：GlobalVariables 持久化与恢复                         |
//+------------------------------------------------------------------+
string Store_Key(const string name)
{
   return "TP37_" + IntegerToString(InpMagic) + "_" + _Symbol + "_" + name;
}

void Store_Set(const string name, const double v)
{
   GlobalVariableSet(Store_Key(name), v);
}

double Store_Get(const string name, const double def)
{
   string k = Store_Key(name);
   if(!GlobalVariableCheck(k)) return def;
   return GlobalVariableGet(k);
}

// 只在状态变化时调用（锁定/入场/加仓/结束/trail 更新/日界线），不是每个 tick
void Store_SaveAll()
{
   if(!InpStateUseGV) return;
   if(g_readOnly) return;                       // 只读模式不覆盖已存状态
   Store_Set("state",          (double)(int)g_state);
   Store_Set("wave_valid",     g_wave.valid ? 1.0 : 0.0);
   Store_Set("wave_id",        (double)g_wave.id);
   Store_Set("dir",            (double)g_wave.dir);
   Store_Set("startPrice",     g_wave.startPrice);
   Store_Set("startTime",      (double)g_wave.startTime);
   Store_Set("endPrice",       g_wave.endPrice);
   Store_Set("endTime",        (double)g_wave.endTime);
   Store_Set("atrAtEnd",       g_wave.atrAtEnd);
   Store_Set("adxAtEnd",       g_wave.adxAtEnd);
   Store_Set("strengthATR",    g_wave.strengthATR);
   Store_Set("entered",        g_wave.entered ? 1.0 : 0.0);
   Store_Set("lot",            g_wave.lot);
   Store_Set("maxOrders",      (double)g_wave.maxOrders);
   Store_Set("entry1Price",    g_wave.entry1Price);
   Store_Set("ordersOpened",   (double)g_wave.ordersOpened);
   Store_Set("addK",           (double)g_wave.addK);
   Store_Set("trailActive",    g_wave.trailActive ? 1.0 : 0.0);
   Store_Set("trailSL",        g_wave.trailSL);
   Store_Set("enteredTime",    (double)g_wave.enteredTime);
   Store_Set("boundaryUp",     (double)g_boundaryUp);
   Store_Set("boundaryDown",   (double)g_boundaryDown);
   Store_Set("dayKey",         (double)g_dayKey);
   Store_Set("dayStartEquity", g_dayStartEquity);
   Store_Set("haltedToday",    g_haltedToday ? 1.0 : 0.0);
   Store_Set("nextWaveId",     (double)g_nextWaveId);
   // 以下为文档键列表之外的补充键（用于校验/恢复，不改变语义）
   Store_Set("plusDI",         g_wave.plusDI);
   Store_Set("minusDI",        g_wave.minusDI);
   Store_Set("lockedTime",     (double)g_wave.lockedTime);
   Store_Set("entryLevel",     g_wave.entryLevel);
   Store_Set("stopLevel",      g_wave.stopLevel);
   Store_Set("safeMode",       g_safeMode ? 1.0 : 0.0);
   Store_Set("tf",             (double)(int)InpTimeframe);
   Store_Set("lastEndReason",  (double)(int)g_lastEndReason);
}

// 读取 GV 到 g_wave / g_state / boundary / day 状态；没有存档返回 false
bool Store_LoadAll()
{
   if(!InpStateUseGV) return false;
   if(!GlobalVariableCheck(Store_Key("state"))) return false;
   ZeroMemory(g_wave);
   g_wave.valid        = (Store_Get("wave_valid", 0.0) != 0.0);
   g_wave.id           = (ulong)Store_Get("wave_id", 0.0);
   g_wave.dir          = (int)Store_Get("dir", 0.0);
   g_wave.startPrice   = Store_Get("startPrice", 0.0);
   g_wave.startTime    = (datetime)Store_Get("startTime", 0.0);
   g_wave.endPrice     = Store_Get("endPrice", 0.0);
   g_wave.endTime      = (datetime)Store_Get("endTime", 0.0);
   g_wave.atrAtEnd     = Store_Get("atrAtEnd", 0.0);
   g_wave.adxAtEnd     = Store_Get("adxAtEnd", 0.0);
   g_wave.strengthATR  = Store_Get("strengthATR", 0.0);
   g_wave.plusDI       = Store_Get("plusDI", 0.0);
   g_wave.minusDI      = Store_Get("minusDI", 0.0);
   g_wave.lockedTime   = (datetime)Store_Get("lockedTime", 0.0);
   g_wave.entered      = (Store_Get("entered", 0.0) != 0.0);
   g_wave.lot          = Store_Get("lot", 0.0);
   g_wave.maxOrders    = (int)Store_Get("maxOrders", 0.0);
   g_wave.entry1Price  = Store_Get("entry1Price", 0.0);
   g_wave.ordersOpened = (int)Store_Get("ordersOpened", 0.0);
   g_wave.addK         = (int)Store_Get("addK", 0.0);
   g_wave.trailActive  = (Store_Get("trailActive", 0.0) != 0.0);
   g_wave.trailSL      = Store_Get("trailSL", 0.0);
   g_wave.enteredTime  = (datetime)Store_Get("enteredTime", 0.0);
   g_boundaryUp        = (datetime)Store_Get("boundaryUp", 0.0);
   g_boundaryDown      = (datetime)Store_Get("boundaryDown", 0.0);
   g_dayKey            = (int)Store_Get("dayKey", 0.0);
   g_dayStartEquity    = Store_Get("dayStartEquity", 0.0);
   g_haltedToday       = (Store_Get("haltedToday", 0.0) != 0.0);
   g_nextWaveId        = (ulong)Store_Get("nextWaveId", 1.0);
   if(g_nextWaveId == 0) g_nextWaveId = 1;
   g_safeMode          = (Store_Get("safeMode", 0.0) != 0.0);
   g_lastEndReason     = (ENUM_WAVE_END_REASON)(int)Store_Get("lastEndReason", 0.0);
   double savedEntry   = Store_Get("entryLevel", 0.0);
   double savedStop    = Store_Get("stopLevel", 0.0);

   if(g_wave.valid && g_wave.dir != 1 && g_wave.dir != -1)
   {
      Log_Warn("RECOVER", "GV 中波段方向非法，丢弃该波段");
      g_wave.valid = false;
   }
   if(g_wave.valid)
   {
      if(g_safeMode || g_wave.startPrice <= 0.0 || g_wave.endPrice <= 0.0)
      {
         // safe-mode 存档：没有波段几何，直接沿用保存的止损价
         g_safeMode = true;
         g_wave.range = 0.0;
         g_wave.entryLevel = savedEntry;
         g_wave.stopLevel = savedStop;
      }
      else
      {
         Wave_Recompute(g_wave);
         bool diff = (MathAbs(g_wave.stopLevel - savedStop) > _Point / 2.0 || MathAbs(g_wave.entryLevel - savedEntry) > _Point / 2.0);
         if(savedStop > 0.0 && diff)
            Log_Warn("RECOVER", "GV 保存的价位与重算不一致(参数可能已修改)，以重算为准: entry " + Util_P(savedEntry) + "→" + Util_P(g_wave.entryLevel) +
                     " stop " + Util_P(savedStop) + "→" + Util_P(g_wave.stopLevel));
      }
   }
   else g_safeMode = false;

   if(!g_wave.valid)        g_state = ST_SCAN;
   else if(g_wave.entered)  g_state = ST_IN_POSITION;
   else                     g_state = ST_WAVE_WAITING;
   return true;
}

void Store_Clear()
{
   GlobalVariablesDeleteAll("TP37_" + IntegerToString(InpMagic) + "_" + _Symbol + "_");
}

//+------------------------------------------------------------------+
//| 持仓与历史工具（一律按 魔术号 + 品种 过滤）                      |
//+------------------------------------------------------------------+
int Pos_Collect(ulong &tickets[])
{
   ArrayResize(tickets, 0);
   int n = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      string sym = PositionGetSymbol(i);          // 同时选中该持仓
      if(sym != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      ArrayResize(tickets, n + 1);
      tickets[n] = (ulong)PositionGetInteger(POSITION_TICKET);
      n++;
   }
   return n;
}

// 整组统计：均价 = Σ(price×volume)/Σvolume；净头寸账户即该持仓自身
void Group_Stats(double &avg, double &volume, double &floating, int &count)
{
   avg = 0.0;
   volume = 0.0;
   floating = 0.0;
   count = 0;
   double sumPV = 0.0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      string sym = PositionGetSymbol(i);
      if(sym != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      double v = PositionGetDouble(POSITION_VOLUME);
      sumPV += PositionGetDouble(POSITION_PRICE_OPEN) * v;
      volume += v;
      floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      count++;
   }
   if(volume > 0.0) avg = sumPV / volume;
}

// 汇总 fromTime 以来本 EA 持仓的成交：已实现盈亏、最近一笔出场成交的价格与原因
// 先用 IN 成交(魔术号匹配)收集持仓 ID，再按持仓 ID 匹配出场成交（服务器 SL/TP 成交的魔术号不一定可靠）
void Hist_Summary(const datetime fromTime, double &pnl, double &lastOutPrice, ENUM_DEAL_REASON &lastReason, bool &foundOut)
{
   pnl = 0.0;
   lastOutPrice = 0.0;
   lastReason = DEAL_REASON_CLIENT;
   foundOut = false;
   if(!HistorySelect(fromTime, (datetime)(TimeCurrent() + 86400))) return;
   int total = HistoryDealsTotal();
   long ids[];
   int nIds = 0;
   for(int i = 0; i < total; i++)
   {
      ulong tkIn = HistoryDealGetTicket(i);
      if(tkIn == 0) continue;
      if(HistoryDealGetString(tkIn, DEAL_SYMBOL) != _Symbol) continue;
      if(HistoryDealGetInteger(tkIn, DEAL_MAGIC) != InpMagic) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(tkIn, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
      long pid = HistoryDealGetInteger(tkIn, DEAL_POSITION_ID);
      bool known = false;
      for(int j = 0; j < nIds; j++)
      {
         if(ids[j] == pid) { known = true; break; }
      }
      if(!known)
      {
         ArrayResize(ids, nIds + 1);
         ids[nIds] = pid;
         nIds++;
      }
   }
   datetime lastTime = 0;
   for(int k = 0; k < total; k++)
   {
      ulong tk = HistoryDealGetTicket(k);
      if(tk == 0) continue;
      if(HistoryDealGetString(tk, DEAL_SYMBOL) != _Symbol) continue;
      bool mine = false;
      if(nIds > 0)
      {
         long pid2 = HistoryDealGetInteger(tk, DEAL_POSITION_ID);
         for(int m = 0; m < nIds; m++)
         {
            if(ids[m] == pid2) { mine = true; break; }
         }
      }
      else mine = (HistoryDealGetInteger(tk, DEAL_MAGIC) == InpMagic);
      if(!mine) continue;
      pnl += HistoryDealGetDouble(tk, DEAL_PROFIT) + HistoryDealGetDouble(tk, DEAL_SWAP) +
             HistoryDealGetDouble(tk, DEAL_COMMISSION) + HistoryDealGetDouble(tk, DEAL_FEE);
      ENUM_DEAL_ENTRY de = (ENUM_DEAL_ENTRY)HistoryDealGetInteger(tk, DEAL_ENTRY);
      if(de == DEAL_ENTRY_OUT || de == DEAL_ENTRY_OUT_BY || de == DEAL_ENTRY_INOUT)
      {
         datetime dtm = (datetime)HistoryDealGetInteger(tk, DEAL_TIME);
         if(dtm >= lastTime)
         {
            lastTime = dtm;
            lastOutPrice = HistoryDealGetDouble(tk, DEAL_PRICE);
            lastReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(tk, DEAL_REASON);
            foundOut = true;
         }
      }
   }
}

//+------------------------------------------------------------------+
//| TradeExec：带重试的下单/平仓/改单                                |
//+------------------------------------------------------------------+
bool Trade_IsRetryable(const uint retcode)
{
   return (retcode == TRADE_RETCODE_REQUOTE || retcode == TRADE_RETCODE_PRICE_CHANGED ||
           retcode == TRADE_RETCODE_PRICE_OFF || retcode == TRADE_RETCODE_TIMEOUT ||
           retcode == TRADE_RETCODE_CONNECTION || retcode == TRADE_RETCODE_TOO_MANY_REQUESTS);
}

// 市价开仓。底线 R2：sl 必须 > 0 且方向/最小距离合法，否则不发送
bool Trade_Open(const int dir, const double lot, const double sl, const double tp, const string comment)
{
   g_lastFillPrice = 0.0;
   if(lot <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 拒绝: 手数<=0");
      return false;
   }
   if(sl <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 拒绝: 没有止损价(底线R2，不下无止损单)");
      return false;
   }
   double minDist = Util_MinStopDist();
   string fullComment = InpOrderComment + "_" + comment;
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      if(!Util_RefreshTick())
      {
         Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 无有效报价");
         break;
      }
      double refPrice = (dir > 0) ? g_tick.ask : g_tick.bid;      // 成交参考价
      double slRef    = (dir > 0) ? g_tick.bid : g_tick.ask;      // 服务器触发 SL/TP 的价格
      double slDist   = (dir > 0) ? (slRef - sl) : (sl - slRef);
      if(slDist <= minDist)
      {
         Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 拒绝: SL 方向错误或不满足经纪商最小距离 sl=" + Util_P(sl) + " ref=" + Util_P(slRef) +
                   " minDist=" + Util_P(minDist));
         return false;
      }
      double tpSend = tp;
      if(tpSend > 0.0)
      {
         double tpDist = (dir > 0) ? (tpSend - slRef) : (slRef - tpSend);
         if(tpDist <= minDist) tpSend = 0.0;       // 服务器 TP 不合法则不带，仅靠 EA 内部软判断
      }
      bool ok = false;
      if(dir > 0) ok = g_trade.Buy(lot, _Symbol, 0.0, sl, tpSend, fullComment);
      else        ok = g_trade.Sell(lot, _Symbol, 0.0, sl, tpSend, fullComment);
      uint rc = g_trade.ResultRetcode();
      // DONE_PARTIAL 也视为成功：持仓已存在且带 SL，Group_Stats 以实际持仓为准
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL))
      {
         double fill = g_trade.ResultPrice();
         if(fill <= 0.0)
         {
            ulong deal = g_trade.ResultDeal();
            if(deal > 0 && HistoryDealSelect(deal)) fill = HistoryDealGetDouble(deal, DEAL_PRICE);
         }
         if(fill <= 0.0) fill = refPrice;
         g_lastFillPrice = fill;
         Util_RefreshTick();
         return true;
      }
      Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN " + Util_DirName(dir) + " lot=" + Util_D(lot, 2) + " sl=" + Util_P(sl) + " tp=" + Util_P(tpSend) +
                " retcode=" + Util_I((long)rc) + " " + g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

bool Trade_Close(const ulong ticket)
{
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      if(!PositionSelectByTicket(ticket)) return true;           // 已不存在（被服务器 SL/TP 平掉）
      bool ok = g_trade.PositionClose(ticket, (ulong)InpSlippagePoints);
      uint rc = g_trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL)) return true;
      Log_Write(LOG_ERROR, "TRADE_ERR", "CLOSE ticket=" + Util_I((long)ticket) + " retcode=" + Util_I((long)rc) + " " +
                g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

// 修改 SL/TP。底线 R2：绝不把 SL 改成 0
bool Trade_ModifySLTP(const ulong ticket, const double sl, const double tp)
{
   if(sl <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "MODIFY 拒绝: 不允许把 SL 设为 0 ticket=" + Util_I((long)ticket));
      return false;
   }
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      if(!PositionSelectByTicket(ticket)) return false;
      bool ok = g_trade.PositionModify(ticket, sl, tp);
      uint rc = g_trade.ResultRetcode();
      if(rc == TRADE_RETCODE_NO_CHANGES) return true;
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED)) return true;
      Log_Write(LOG_ERROR, "TRADE_ERR", "MODIFY ticket=" + Util_I((long)ticket) + " sl=" + Util_P(sl) + " tp=" + Util_P(tp) +
                " retcode=" + Util_I((long)rc) + " " + g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

//+------------------------------------------------------------------+
//| SwingTracker：波段几何、终点更新、作废判断                       |
//+------------------------------------------------------------------+
// 纯函数：回调百分比
double Wave_RetracePct_Pure(const int dir, const double endPrice, const double range, const double price)
{
   if(range <= 0.0) return 0.0;
   if(dir > 0) return (endPrice - price) / range * 100.0;
   return (price - endPrice) / range * 100.0;
}

// 纯函数：由起终点计算 range / entryLevel / stopLevel
void Wave_Recompute_Pure(const int dir, const double startPrice, const double endPrice, const double entryPct, const double stopPct,
                         const double bufferPips, const double pip, const int dg, double &range, double &entryLevel, double &stopLevel)
{
   range      = MathAbs(endPrice - startPrice);
   entryLevel = NormalizeDouble(endPrice - dir * entryPct / 100.0 * range, dg);
   stopLevel  = NormalizeDouble(endPrice - dir * (stopPct / 100.0 * range + bufferPips * pip), dg);
}

double Wave_RetracePct(const SWave &w, const double price)
{
   return Wave_RetracePct_Pure(w.dir, w.endPrice, w.range, price);
}

void Wave_Recompute(SWave &w)
{
   double rg = 0.0, el = 0.0, sl = 0.0;
   Wave_Recompute_Pure(w.dir, w.startPrice, w.endPrice, InpEntryRetracePct, InpStopRetracePct, InpStopBufferPips, g_pip, _Digits, rg, el, sl);
   w.range = rg;
   w.entryLevel = el;
   w.stopLevel = sl;
}

double Wave_EntryRef(const SWave &w)
{
   return (w.dir > 0) ? g_tick.ask : g_tick.bid;     // 实际成交价
}

double Wave_StopRef(const SWave &w)
{
   return (w.dir > 0) ? g_tick.bid : g_tick.ask;     // 服务器触发 SL 的价格
}

// 未入场时用实时 Bid 更新终点（新高/新低）；强度数据保留锁定时的值
bool Wave_ExtendEnd(SWave &w, const double bid, string &msg)
{
   double newEnd = 0.0;
   if(w.dir > 0 && bid > w.endPrice) newEnd = bid;
   else if(w.dir < 0 && bid < w.endPrice) newEnd = bid;
   else return false;
   double oldEnd = w.endPrice;
   w.endPrice = newEnd;
   w.endTime = TimeCurrent();
   Wave_Recompute(w);
   msg = "id=" + Util_I((long)w.id) + " end " + Util_P(oldEnd) + "→" + Util_P(newEnd) + " range=" + Util_P(w.range) +
         " entryLevel=" + Util_P(w.entryLevel) + " stopLevel=" + Util_P(w.stopLevel);
   return true;
}

// 未入场波段的作废判断：越过止损% / 越过入场窗口 / 过期
bool Wave_CheckInvalidation(SWave &w, ENUM_WAVE_END_REASON &reason, string &msg)
{
   reason = END_NONE;
   msg = "";
   double stopPct  = Wave_RetracePct(w, Wave_StopRef(w));
   double entryPct = Wave_RetracePct(w, Wave_EntryRef(w));
   if(stopPct >= InpStopRetracePct - 1e-9)
   {
      reason = END_GAP_PAST_STOP;
      msg = "回调" + Util_D(stopPct, 2) + "% >= 止损" + Util_D(InpStopRetracePct, 2) + "%，未入场";
      return true;
   }
   if(entryPct > InpLateEntryMaxPct + 1e-9)
   {
      reason = END_MISSED_ENTRY;
      msg = "回调" + Util_D(entryPct, 2) + "% 越过入场窗口上限" + Util_D(InpLateEntryMaxPct, 2) + "%";
      return true;
   }
   int age = iBarShift(_Symbol, InpTimeframe, w.endTime, false);
   if(age > InpWaveMaxAgeBars)
   {
      reason = END_EXPIRED;
      msg = "终点距今" + Util_I(age) + "根K线 > " + Util_I(InpWaveMaxAgeBars);
      return true;
   }
   return false;
}

// 锁定：赋给 g_wave，分配 id，持久化，画图
void Wave_Lock(const SWave &cand)
{
   g_wave = cand;
   g_wave.valid = true;
   g_wave.id = g_nextWaveId;
   g_nextWaveId++;
   g_wave.entered = false;
   g_wave.lot = 0.0;
   g_wave.maxOrders = 0;
   g_wave.entry1Price = 0.0;
   g_wave.ordersOpened = 0;
   g_wave.addK = 0;
   g_wave.trailActive = false;
   g_wave.trailSL = 0.0;
   g_wave.enteredTime = 0;
   g_wave.lockedTime = TimeCurrent();
   g_safeMode = false;
   g_waveDirty = false;
   g_state = ST_WAVE_WAITING;
   Store_SaveAll();
   Draw_Wave(g_wave);
   Log_Write(LOG_INFO, "WAVE_LOCKED", "id=" + Util_I((long)g_wave.id) + " dir=" + Util_DirName(g_wave.dir) +
             " start=" + Util_P(g_wave.startPrice) + "@" + Util_T(g_wave.startTime) +
             " end=" + Util_P(g_wave.endPrice) + "@" + Util_T(g_wave.endTime) +
             " range=" + Util_P(g_wave.range) + " ATR@end=" + Util_P(g_wave.atrAtEnd) +
             " strengthATR=" + Util_D(g_wave.strengthATR, 2) + " ADX@end=" + Util_D(g_wave.adxAtEnd, 2) +
             " +DI=" + Util_D(g_wave.plusDI, 2) + " -DI=" + Util_D(g_wave.minusDI, 2) +
             " entryLevel=" + Util_P(g_wave.entryLevel) + " stopLevel=" + Util_P(g_wave.stopLevel));
}

// 结束：更新 boundary，清空 g_wave，状态 → ST_SCAN
void Wave_End(const ENUM_WAVE_END_REASON reason, const string msg)
{
   double refPrice = 0.0;
   double pct = 0.0;
   if(g_tickValid)
   {
      refPrice = Wave_StopRef(g_wave);
      if(!g_safeMode) pct = Wave_RetracePct(g_wave, refPrice);
   }
   Log_Write(LOG_INFO, "WAVE_END", "id=" + Util_I((long)g_wave.id) + " dir=" + Util_DirName(g_wave.dir) + " reason=" + EnumToString(reason) +
             " msg=" + msg + " price=" + Util_P(refPrice) + " retrace=" + Util_D(pct, 2) + "%");
   if(g_wave.endTime > 0)
   {
      if(g_wave.dir > 0)
      {
         if(g_wave.endTime > g_boundaryUp) g_boundaryUp = g_wave.endTime;
      }
      else
      {
         if(g_wave.endTime > g_boundaryDown) g_boundaryDown = g_wave.endTime;
      }
   }
   Draw_MarkWaveEnded(g_wave, reason);            // 线条改灰并标注结束原因，保留历史
   g_lastEndReason = reason;
   g_wave.valid = false;
   g_state = ST_SCAN;
   g_safeMode = false;
   g_closing = false;
   g_waveDirty = false;
   Store_SaveAll();
}

//+------------------------------------------------------------------+
//| TrendScanner：摆动点、候选波段、强趋势判定                       |
//+------------------------------------------------------------------+
// 分形摆动点：该K线的低/高严格低于/高于左右各 N 根；i >= N+1 保证右侧 N 根都已收盘
int Scan_PivotsFractal(const bool low, const MqlRates &rates[], const int count, SPivot &pivots[])
{
   ArrayResize(pivots, 0);
   int n = 0;
   int nb = InpFractalBars;
   for(int i = nb + 1; i <= count - nb - 1; i++)
   {
      bool isPivot = true;
      for(int k = 1; k <= nb; k++)
      {
         if(low)
         {
            if(!(rates[i].low < rates[i - k].low && rates[i].low < rates[i + k].low)) { isPivot = false; break; }
         }
         else
         {
            if(!(rates[i].high > rates[i - k].high && rates[i].high > rates[i + k].high)) { isPivot = false; break; }
         }
      }
      if(!isPivot) continue;
      ArrayResize(pivots, n + 1, 64);
      pivots[n].time  = rates[i].time;
      pivots[n].price = low ? rates[i].low : rates[i].high;
      pivots[n].shift = i;
      n++;
   }
   return n;                                    // 按 shift 从小到大 = 时间从新到旧
}

// ZigZag(ATR 阈值)摆动点：从旧到新遍历，只输出已确认的摆动点；同一根K线最多确认一个方向
int Scan_PivotsZigZag(const bool low, const MqlRates &rates[], const int count, SPivot &pivots[])
{
   ArrayResize(pivots, 0);
   if(count < 3 || ArraySize(g_bufATR) < count) return 0;
   SPivot tmp[];                                // 旧 → 新
   int n = 0;
   int trend = 0;
   double extHigh = rates[count - 1].high;
   int    extHighShift = count - 1;
   double extLow  = rates[count - 1].low;
   int    extLowShift  = count - 1;
   for(int i = count - 2; i >= 1; i--)
   {
      double atr = g_bufATR[i];
      double thr = DBL_MAX;                     // ATR 无效时只跟踪极值，不确认
      if(atr > 0.0 && atr != EMPTY_VALUE) thr = InpZigZagATRMult * atr;
      bool handled = false;
      if(trend >= 0)                            // 向上或未定
      {
         if(rates[i].high > extHigh) { extHigh = rates[i].high; extHighShift = i; }
         if(extHigh - rates[i].low >= thr)
         {
            if(!low)
            {
               ArrayResize(tmp, n + 1, 64);
               tmp[n].time = rates[extHighShift].time;
               tmp[n].price = extHigh;
               tmp[n].shift = extHighShift;
               n++;
            }
            trend = -1;
            extLow = rates[i].low;
            extLowShift = i;
            handled = true;
         }
      }
      if(!handled && trend <= 0)                // 向下或未定
      {
         if(rates[i].low < extLow) { extLow = rates[i].low; extLowShift = i; }
         if(rates[i].high - extLow >= thr)
         {
            if(low)
            {
               ArrayResize(tmp, n + 1, 64);
               tmp[n].time = rates[extLowShift].time;
               tmp[n].price = extLow;
               tmp[n].shift = extLowShift;
               n++;
            }
            trend = 1;
            extHigh = rates[i].high;
            extHighShift = i;
         }
      }
   }
   ArrayResize(pivots, n);
   for(int j = 0; j < n; j++) pivots[j] = tmp[n - 1 - j];      // 反转为 新 → 旧
   return n;
}

int Scan_GetPivots(const bool low, const MqlRates &rates[], const int count, SPivot &pivots[])
{
   if(InpSwingMode == SWING_ZIGZAG) return Scan_PivotsZigZag(low, rates, count, pivots);
   return Scan_PivotsFractal(low, rates, count, pivots);
}

// 构造某一方向的候选波段（不含强度判断）。dir=+1：起点=更高低点链最早的低点，终点=其后最高价
bool Scan_BuildCandidate(const int dir, const MqlRates &rates[], SWave &cand, string &whyNot)
{
   ZeroMemory(cand);
   whyNot = "";
   int count = ArraySize(rates);
   SPivot piv[];
   int np = Scan_GetPivots(dir > 0, rates, count, piv);
   if(np <= 0)
   {
      whyNot = (dir > 0) ? "无摆动低点" : "无摆动高点";
      return false;
   }
   // 1. 起点：从最新的摆动点向更早延伸（上涨：更早的低点更低；下跌：更早的高点更高）
   datetime boundary = (dir > 0) ? g_boundaryUp : g_boundaryDown;
   if(piv[0].time <= boundary)
   {
      whyNot = "起点早于boundary(该方向波段已用过)";
      return false;
   }
   int ci = 0;
   for(int j = 1; j < np; j++)
   {
      bool further = (dir > 0) ? (piv[j].price < piv[ci].price) : (piv[j].price > piv[ci].price);
      if(further && piv[j].time > boundary && (piv[j].shift - piv[0].shift) <= InpMaxLegBars) ci = j;
      else break;
   }
   int startShift = piv[ci].shift;
   // 2. 终点：起点之后已收盘K线（下标 1 .. startShift-1）的最高 high / 最低 low；相等取较新者
   int endShift = -1;
   double endPrice = 0.0;
   for(int s = 1; s <= startShift - 1; s++)
   {
      double v = (dir > 0) ? rates[s].high : rates[s].low;
      bool better = (endShift < 0);
      if(!better) better = (dir > 0) ? (v > endPrice) : (v < endPrice);
      if(better) { endShift = s; endPrice = v; }
   }
   if(endShift < 0)
   {
      whyNot = "起点后无K线";
      return false;
   }
   cand.dir        = dir;
   cand.startPrice = piv[ci].price;
   cand.startTime  = piv[ci].time;
   cand.endPrice   = endPrice;
   cand.endTime    = rates[endShift].time;
   cand.range      = dir * (cand.endPrice - cand.startPrice);
   if(cand.range <= 0.0)
   {
      whyNot = "range<=0";
      return false;
   }
   // 3. 强度数据取终点那根K线的指标值
   if(ArraySize(g_bufATR) <= endShift || ArraySize(g_bufADX) <= endShift || ArraySize(g_bufPDI) <= endShift || ArraySize(g_bufMDI) <= endShift)
   {
      whyNot = "指标数据不足";
      return false;
   }
   cand.atrAtEnd = g_bufATR[endShift];
   cand.adxAtEnd = g_bufADX[endShift];
   cand.plusDI   = g_bufPDI[endShift];
   cand.minusDI  = g_bufMDI[endShift];
   if(cand.atrAtEnd <= 0.0 || cand.atrAtEnd == EMPTY_VALUE || cand.adxAtEnd == EMPTY_VALUE)
   {
      whyNot = "终点K线指标值无效";
      return false;
   }
   cand.strengthATR = cand.range / cand.atrAtEnd;
   Wave_Recompute(cand);
   // 4. 已发生的回调检查（终点之后已收盘K线的最低价/最高价）
   double maxRetrace = 0.0;
   if(endShift > 1)
   {
      double ext = (dir > 0) ? rates[1].low : rates[1].high;
      for(int q = 2; q <= endShift - 1; q++)
      {
         if(dir > 0) { if(rates[q].low < ext) ext = rates[q].low; }
         else        { if(rates[q].high > ext) ext = rates[q].high; }
      }
      maxRetrace = Wave_RetracePct(cand, ext);
   }
   if(maxRetrace >= InpStopRetracePct - 1e-9)
   {
      whyNot = "已回调" + Util_D(maxRetrace, 1) + "% 超过止损%(END_TOUCHED_BEFORE_START)";
      return false;
   }
   if(maxRetrace >= InpEntryRetracePct - 1e-9)
   {
      // 历史上已到过入场位：只有当前实时价仍在入场窗口内才允许（第 9.2 节，保守处理）
      double curRetrace = Wave_RetracePct(cand, Wave_EntryRef(cand));
      if(curRetrace < InpEntryRetracePct - 1e-9 || curRetrace > InpLateEntryMaxPct + 1e-9)
      {
         whyNot = "入场位已被触及(历史回调" + Util_D(maxRetrace, 1) + "%)且当前回调" + Util_D(curRetrace, 1) + "%不在窗口内";
         // 推进 boundary，避免每根K线重复评估同一波段
         bool moved = false;
         if(dir > 0) { if(cand.endTime > g_boundaryUp)   { g_boundaryUp = cand.endTime;   moved = true; } }
         else        { if(cand.endTime > g_boundaryDown) { g_boundaryDown = cand.endTime; moved = true; } }
         if(moved) Store_SaveAll();
         return false;
      }
   }
   // 5. 过期
   if(endShift > InpWaveMaxAgeBars)
   {
      whyNot = "波段过期(终点距今" + Util_I(endShift) + "根)";
      return false;
   }
   cand.valid = true;
   return true;
}

// 强趋势判定（终点那根K线的指标值）
bool Scan_IsStrong(SWave &w, string &whyNot)
{
   if(w.strengthATR < InpMinRangeATR)
   {
      whyNot = "幅度/ATR=" + Util_D(w.strengthATR, 2) + " < K=" + Util_D(InpMinRangeATR, 2);
      return false;
   }
   if(w.adxAtEnd < InpMinADX)
   {
      whyNot = "ADX=" + Util_D(w.adxAtEnd, 2) + " < min=" + Util_D(InpMinADX, 2);
      return false;
   }
   if(InpRequireDIAgree)
   {
      if(w.dir > 0 && !(w.plusDI > w.minusDI)) { whyNot = "DI方向不一致"; return false; }
      if(w.dir < 0 && !(w.minusDI > w.plusDI)) { whyNot = "DI方向不一致"; return false; }
   }
   return true;
}

// 扫描并返回最佳候选波段（上涨/下跌各评估一次，取 strengthATR 较大者；相等取终点较新者）
// 选择：InpDirectionMode 禁止的方向直接跳过（伪代码推荐的做法），不识别也不画
bool Scan_FindStrongWave(SWave &out, string &whyNot)
{
   whyNot = "";
   g_scanDataOK = false;
   if(!Util_RefreshTick())
   {
      whyNot = "无有效报价";
      return false;
   }
   int need = InpLookbackBars + 2 * InpFractalBars + 5;
   MqlRates rates[];
   ArraySetAsSeries(rates, true);
   int copied = CopyRates(_Symbol, InpTimeframe, 0, need, rates);
   if((double)copied < need * 0.8)
   {
      whyNot = "历史不足(" + Util_I(copied) + "/" + Util_I(need) + ")";
      g_scanDataOK = g_isTester;                // 测试器内历史只随新K线增长；实盘稍后重试(历史可能仍在下载)
      return false;
   }
   if(BarsCalculated(g_hATR) < copied || BarsCalculated(g_hADX) < copied)
   {
      whyNot = "指标未就绪";
      return false;
   }
   ArraySetAsSeries(g_bufATR, true);
   ArraySetAsSeries(g_bufADX, true);
   ArraySetAsSeries(g_bufPDI, true);
   ArraySetAsSeries(g_bufMDI, true);
   if(CopyBuffer(g_hATR, 0, 0, copied, g_bufATR) != copied || CopyBuffer(g_hADX, 0, 0, copied, g_bufADX) != copied ||
      CopyBuffer(g_hADX, 1, 0, copied, g_bufPDI) != copied || CopyBuffer(g_hADX, 2, 0, copied, g_bufMDI) != copied)
   {
      whyNot = "CopyBuffer失败 err=" + Util_I(GetLastError());
      Log_Write(LOG_ERROR, "SCAN", whyNot);
      return false;
   }
   g_scanDataOK = true;

   bool have = false;
   SWave best;
   ZeroMemory(best);
   for(int d = 0; d < 2; d++)
   {
      int dir = (d == 0) ? 1 : -1;
      string dn = Util_DirName(dir);
      if(!Util_DirAllowed(dir))
      {
         whyNot += dn + ": 方向被 InpDirectionMode 禁用; ";
         continue;
      }
      SWave cand;
      ZeroMemory(cand);
      string why = "";
      if(!Scan_BuildCandidate(dir, rates, cand, why))
      {
         whyNot += dn + ": " + why + "; ";
         continue;
      }
      if(!Scan_IsStrong(cand, why))
      {
         whyNot += dn + ": " + why + " (range=" + Util_P(cand.range) + " end=" + Util_P(cand.endPrice) + "); ";
         continue;
      }
      if(!have || cand.strengthATR > best.strengthATR || (cand.strengthATR == best.strengthATR && cand.endTime > best.endTime))
      {
         best = cand;
         have = true;
      }
   }
   if(!have)
   {
      whyNot = "无强趋势波段 | " + whyNot;
      return false;
   }
   out = best;
   return true;
}

//+------------------------------------------------------------------+
//| PositionSizer：手数、最坏亏损、风险上限                          |
//+------------------------------------------------------------------+
double Size_UsdPerLotPerDollar()
{
   return g_tickValuePerUsdPerLot;             // SYMBOL_TRADE_TICK_VALUE / SYMBOL_TRADE_TICK_SIZE，不硬编码 100
}

// 纯函数：净值 / X × 0.01
double Size_RawLotByEquity_Pure(const double equity, const double lpe)
{
   if(lpe <= 0.0) return 0.0;
   return equity / lpe * 0.01;
}

double Size_RawLotByEquity()
{
   if(InpFixedLot > 0.0) return InpFixedLot;
   return Size_RawLotByEquity_Pure(AccountInfoDouble(ACCOUNT_EQUITY), (double)InpLotPerEquity);
}

// 纯函数：向下取整到步长；clampMin=true 时不足最小手数按最小手数；不超过 vmax
double Size_NormalizeVolume_Pure(const double lots, const double step, const double vmin, const double vmax, const bool clampMin)
{
   if(step <= 0.0) return 0.0;
   double v = MathFloor(lots / step + 1e-9) * step;        // 加 1e-9 防浮点误差
   if(clampMin && v < vmin) v = vmin;
   if(v > vmax) v = vmax;
   return NormalizeDouble(v, Util_StepDigits(step));
}

double Size_VolMax()
{
   return MathMin(InpMaxLot, g_volMax);
}

double Size_NormalizeVolume(const double lots)
{
   return Size_NormalizeVolume_Pure(lots, g_volStep, g_volMin, Size_VolMax(), true);
}

// 向下取整但不夹最小值（风险上限缩手数用）
double Size_NormalizeVolume_NoMinClamp(const double lots)
{
   return Size_NormalizeVolume_Pure(lots, g_volStep, g_volMin, Size_VolMax(), false);
}

// 纯函数：不考虑风险上限时，入场价到止损价之间能容纳多少单（含第一单）
int Size_PlannedOrders_Pure(const int dir, const double firstPrice, const double stopLevel, const double stepPrice,
                            const double minAddToStop, const int maxAdds, const int maxOpenPositions)
{
   int n = 1;
   int k = 1;
   if(stepPrice <= 0.0) return n;
   while(k < 100000)                            // 上界仅为防御，正常由止损价截断
   {
      if(maxAdds > 0 && k > maxAdds) break;
      if(n + 1 > maxOpenPositions) break;
      double pk = firstPrice - dir * k * stepPrice;
      double distToStop = (dir > 0) ? (pk - stopLevel) : (stopLevel - pk);
      if(distToStop < minAddToStop - 1e-9 || distToStop <= 0.0) break;
      n++;
      k++;
   }
   return n;
}

int Size_PlannedOrders(const SWave &w, const double firstPrice)
{
   return Size_PlannedOrders_Pure(w.dir, firstPrice, w.stopLevel, InpAddStepPips * g_pip, InpMinAddToStopPips * g_pip, InpMaxAdds, InpMaxOpenPositions);
}

// 纯函数：所有订单都打满后触及止损的亏损（账户币种）；每单保守计入一次点差
double Size_WorstCaseLoss_Pure(const int dir, const double firstPrice, const double stopLevel, const double lot, const int maxOrders,
                               const double stepPrice, const double usdPerLotPerDollar, const double spreadPrice)
{
   double loss = 0.0;
   for(int k = 0; k < maxOrders; k++)
   {
      double pk = firstPrice - dir * k * stepPrice;
      loss += lot * MathAbs(pk - stopLevel) * usdPerLotPerDollar;
      loss += lot * spreadPrice * usdPerLotPerDollar;
   }
   return loss;
}

double Size_WorstCaseLoss(const SWave &w, const double firstPrice, const double lot, const int maxOrders)
{
   return Size_WorstCaseLoss_Pure(w.dir, firstPrice, w.stopLevel, lot, maxOrders, InpAddStepPips * g_pip, Size_UsdPerLotPerDollar(), Util_SpreadPrice());
}

// 纯函数：风险上限缩放。先缩手数；缩到最小手数仍超出则减少订单数；仍超出返回 0
// 注意：这里只会"缩小"手数，绝不放大（底线 R1 的一部分）
double Size_ComputeLot_Pure(const int dir, const double firstPrice, const double stopLevel, const double lotIn, const int planned,
                            const double equity, const double capPct, const double stepPrice, const double usdPerLotPerDollar,
                            const double spreadPrice, const double volStep, const double volMin, const double volMax,
                            int &maxOrdersAllowed, double &worstOut)
{
   double lot = lotIn;
   maxOrdersAllowed = planned;
   worstOut = Size_WorstCaseLoss_Pure(dir, firstPrice, stopLevel, lot, planned, stepPrice, usdPerLotPerDollar, spreadPrice);
   if(capPct <= 0.0) return lot;
   double cap = equity * capPct / 100.0;
   if(worstOut <= cap + 1e-9) return lot;
   // 第一步：按比例缩手数（向下取整，不夹最小值），再复核，仍超出则逐步减一个步长
   int sd = Util_StepDigits(volStep);
   double lot2 = Size_NormalizeVolume_Pure(lot * cap / worstOut, volStep, volMin, volMax, false);
   int guard = 0;
   while(lot2 >= volMin - 1e-12 && guard < 1000 &&
         Size_WorstCaseLoss_Pure(dir, firstPrice, stopLevel, lot2, planned, stepPrice, usdPerLotPerDollar, spreadPrice) > cap + 1e-9)
   {
      lot2 = NormalizeDouble(lot2 - volStep, sd);
      guard++;
   }
   if(lot2 >= volMin - 1e-12)
   {
      worstOut = Size_WorstCaseLoss_Pure(dir, firstPrice, stopLevel, lot2, planned, stepPrice, usdPerLotPerDollar, spreadPrice);
      return lot2;
   }
   // 第二步：用最小手数，减少可加仓次数
   lot = volMin;
   for(int n = planned; n >= 1; n--)
   {
      double wc = Size_WorstCaseLoss_Pure(dir, firstPrice, stopLevel, lot, n, stepPrice, usdPerLotPerDollar, spreadPrice);
      if(wc <= cap + 1e-9)
      {
         maxOrdersAllowed = n;
         worstOut = wc;
         return lot;
      }
   }
   maxOrdersAllowed = 0;
   return 0.0;                                  // 风险上限不允许任何入场
}

// 仅计算（不打日志、不查保证金）：Entry_CheckGuards 用它得到"确定后的下单手数"再查保证金
double Size_PreviewLot(const SWave &w, const double firstPrice)
{
   int mo = 0;
   double worst = 0.0;
   double norm = Size_NormalizeVolume(Size_RawLotByEquity());
   int planned = Size_PlannedOrders(w, firstPrice);
   return Size_ComputeLot_Pure(w.dir, firstPrice, w.stopLevel, norm, planned, AccountInfoDouble(ACCOUNT_EQUITY), InpMaxWaveRiskPct,
                               InpAddStepPips * g_pip, Size_UsdPerLotPerDollar(), Util_SpreadPrice(), g_volStep, g_volMin, Size_VolMax(), mo, worst);
}

// 第一单手数（只在第一单时计算一次，写入 w.lot 后整个波段不变）
double Size_ComputeLot(const SWave &w, const double firstPrice, int &maxOrdersAllowed)
{
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double raw = Size_RawLotByEquity();
   double norm = Size_NormalizeVolume(raw);
   int planned = Size_PlannedOrders(w, firstPrice);
   double worst = 0.0;
   double cap = equity * InpMaxWaveRiskPct / 100.0;
   maxOrdersAllowed = planned;
   double lot = Size_ComputeLot_Pure(w.dir, firstPrice, w.stopLevel, norm, planned, equity, InpMaxWaveRiskPct, InpAddStepPips * g_pip,
                                     Size_UsdPerLotPerDollar(), Util_SpreadPrice(), g_volStep, g_volMin, Size_VolMax(), maxOrdersAllowed, worst);
   string head = "equity=" + Util_D(equity, 2) + " LotPerEquity=" + Util_I((int)InpLotPerEquity) + " fixedLot=" + Util_D(InpFixedLot, 2) +
                 " rawLot=" + Util_D(raw, 4) + " normLot=" + Util_D(norm, 2) + " planned=" + Util_I(planned);
   if(lot <= 0.0)
   {
      Log_Write(LOG_INFO, "SIZE", head + " → 风险上限不允许任何入场 cap=" + Util_D(cap, 2));
      return 0.0;
   }
   if(!Guard_MarginOK(w.dir, lot, firstPrice))
   {
      Log_Write(LOG_INFO, "SIZE", head + " lot=" + Util_D(lot, 2) + " → 保证金比例不足");
      return 0.0;
   }
   Log_Write(LOG_INFO, "SIZE", head + " lot=" + Util_D(lot, 2) + " maxOrders=" + Util_I(maxOrdersAllowed) +
             " worstCase=" + Util_D(worst, 2) + " cap=" + ((InpMaxWaveRiskPct > 0.0) ? Util_D(cap, 2) : "off"));
   return lot;
}

//+------------------------------------------------------------------+
//| RiskGuard：点差、时段、新闻、日亏损、保证金、周末                |
//+------------------------------------------------------------------+
bool Guard_SpreadOK()
{
   if(InpMaxSpreadPoints <= 0) return true;
   return (SymbolInfoInteger(_Symbol, SYMBOL_SPREAD) <= (long)InpMaxSpreadPoints);
}

bool Guard_SessionOK()
{
   if(!InpUseSessionFilter) return true;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   if(InpSessionStartHour <= InpSessionEndHour) return (h >= InpSessionStartHour && h < InpSessionEndHour);
   return (h >= InpSessionStartHour || h < InpSessionEndHour);      // 跨午夜
}

// 周五截止。补充：启用周末平仓时，周五 InpWeekendCloseHour 之后同样不开新单（否则开了立刻被平）
bool Guard_FridayOK()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.day_of_week != 5) return true;
   if(InpNoEntryFridayHour < 24 && dt.hour >= InpNoEntryFridayHour) return false;
   if(InpCloseBeforeWeekend && dt.hour >= InpWeekendCloseHour) return false;
   return true;
}

bool Guard_NewsOK()
{
   if(!InpUseNewsFilter) return true;
   datetime now = TimeCurrent();
   int n = ArraySize(g_newsFrom);
   for(int i = 0; i < n; i++)
   {
      if(now >= g_newsFrom[i] && now <= g_newsTo[i]) return false;
   }
   return true;
}

// 下单后预计保证金比例 >= InpMinMarginLevelPct
bool Guard_MarginOK(const int dir, const double lot, const double price)
{
   if(InpMinMarginLevelPct <= 0.0) return true;
   double margin = 0.0;
   ENUM_ORDER_TYPE ot = (dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(!OrderCalcMargin(ot, _Symbol, lot, price, margin)) return false;
   double usedNow = AccountInfoDouble(ACCOUNT_MARGIN);
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double projected = 1e9;
   if(usedNow + margin > 0.0) projected = equity / (usedNow + margin) * 100.0;
   return (projected >= InpMinMarginLevelPct);
}

// 每个 tick 调用：日界线重置（服务器时间 00:00）、日亏损检查
void Guard_DailyCheck()
{
   int key = Util_DayKey(TimeCurrent());
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   if(key != g_dayKey)
   {
      g_dayKey = key;
      g_dayStartEquity = equity;
      g_haltedToday = false;
      Store_SaveAll();
   }
   if(InpMaxDailyLossPct <= 0.0 || g_haltedToday) return;
   if(g_dayStartEquity <= 0.0) return;
   double lossPct = (g_dayStartEquity - equity) / g_dayStartEquity * 100.0;
   if(lossPct >= InpMaxDailyLossPct)
   {
      g_haltedToday = true;
      Log_Write(LOG_INFO, "HALT", "DAILY_LOSS_HALT lossPct=" + Util_D(lossPct, 2) + "% 阈值=" + Util_D(InpMaxDailyLossPct, 2) +
                "% dayStartEquity=" + Util_D(g_dayStartEquity, 2) + " equity=" + Util_D(equity, 2));
      Store_SaveAll();
      // 当日停止期间：不开新单、不加仓；ST_WAVE_WAITING 的波段保持等待
      if(InpDailyLossCloseAll && g_state == ST_IN_POSITION && g_wave.valid && !g_closing)
         Exit_CloseAll(END_DAILY_LOSS, "日亏损" + Util_D(lossPct, 2) + "% >= " + Util_D(InpMaxDailyLossPct, 2) + "%");
   }
}

// 每个 tick 调用：周五 InpWeekendCloseHour 起整组平仓
bool Guard_WeekendCheck()
{
   if(!InpCloseBeforeWeekend) return false;
   if(g_state != ST_IN_POSITION || !g_wave.valid || g_closing) return false;
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   if(dt.day_of_week == 5 && dt.hour >= InpWeekendCloseHour)
   {
      Exit_CloseAll(END_WEEKEND, "周五" + Util_I(dt.hour) + "点 >= 周末平仓时间" + Util_I(InpWeekendCloseHour) + "点");
      return true;
   }
   return false;
}

// 解析一段 "yyyy.mm.dd HH:MM-HH:MM"
bool Guard_ParseNewsSegment(const string seg, datetime &tFrom, datetime &tTo)
{
   tFrom = 0;
   tTo = 0;
   int sp = StringFind(seg, " ");
   if(sp <= 0) return false;
   string datePart = StringSubstr(seg, 0, sp);
   string timePart = StringSubstr(seg, sp + 1);
   StringTrimLeft(timePart);
   StringTrimRight(timePart);
   int dash = StringFind(timePart, "-");
   if(dash <= 0) return false;
   string t1 = StringSubstr(timePart, 0, dash);
   string t2 = StringSubstr(timePart, dash + 1);
   StringTrimLeft(t1);
   StringTrimRight(t1);
   StringTrimLeft(t2);
   StringTrimRight(t2);
   datetime dayStart = 0;
   int m1 = 0, m2 = 0;
   if(!Util_ParseDate(datePart, dayStart)) return false;
   if(!Util_ParseHHMM(t1, m1) || !Util_ParseHHMM(t2, m2)) return false;
   tFrom = (datetime)(dayStart + m1 * 60);
   tTo   = (datetime)(dayStart + m2 * 60);
   if(tTo < tFrom) tTo = (datetime)(tTo + 86400);        // 选择：结束早于开始视为跨午夜（结束在次日）
   return true;
}

// 新闻窗口解析："2026.12.11 15:25-15:45;2026.12.17 21:55-22:30"。任何一段格式错误返回 false
// 选择：空字符串 = 0 个窗口；分号之间的空段（如结尾多一个分号）忽略
bool Guard_ParseNewsWindows(const string s, datetime &from[], datetime &to[])
{
   ArrayResize(from, 0);
   ArrayResize(to, 0);
   string all = s;
   StringTrimLeft(all);
   StringTrimRight(all);
   if(StringLen(all) == 0) return true;
   string parts[];
   int np = StringSplit(all, ';', parts);
   int n = 0;
   for(int i = 0; i < np; i++)
   {
      string seg = parts[i];
      StringTrimLeft(seg);
      StringTrimRight(seg);
      if(StringLen(seg) == 0) continue;
      datetime tFrom = 0, tTo = 0;
      if(!Guard_ParseNewsSegment(seg, tFrom, tTo))
      {
         ArrayResize(from, 0);
         ArrayResize(to, 0);
         return false;
      }
      ArrayResize(from, n + 1);
      ArrayResize(to, n + 1);
      from[n] = tFrom;
      to[n] = tTo;
      n++;
   }
   return true;
}

//+------------------------------------------------------------------+
//| EntryManager：入场条件与第一单                                   |
//+------------------------------------------------------------------+
// 汇总所有开仓类守卫（第一单与加仓共用）。返回 false = 临时拒绝，保持等待
bool Entry_CheckGuards(const bool isAdd, string &why)
{
   why = "";
   if(g_readOnly)            { why = "只读模式(持仓方向混乱)"; return false; }
   if(g_closing)             { why = "正在整组平仓"; return false; }
   if(g_haltedToday)         { why = "当日停止"; return false; }
   if(!Guard_SpreadOK())     { why = "点差过大"; return false; }
   if(!Guard_SessionOK())    { why = "非交易时段"; return false; }
   if(!Guard_NewsOK())       { why = "新闻时段"; return false; }
   if(!Guard_FridayOK())     { why = "周五截止"; return false; }
   // 保证金：用确定后的下单手数检查（加仓 = 锁定手数；第一单 = 风险上限缩放后的手数）
   double price = Wave_EntryRef(g_wave);
   double lot = 0.0;
   if(isAdd) lot = g_wave.lot;
   else      lot = Size_PreviewLot(g_wave, price);
   if(lot > 0.0 && !Guard_MarginOK(g_wave.dir, lot, price)) { why = "保证金比例不足"; return false; }
   if(g_wave.entered && g_wave.ordersOpened >= InpMaxOpenPositions) { why = "已达最大订单数"; return false; }
   if(!Util_TradeAllowed())  { why = "终端禁止自动交易"; return false; }
   return true;
}

// SL 合法性：必须在入场价亏损一侧，满足最小距离参数与经纪商 STOPS_LEVEL
bool Entry_ValidateStop(const SWave &w, const double entryPrice, string &why)
{
   why = "";
   if(w.stopLevel <= 0.0) { why = "没有止损价"; return false; }
   double dist = MathAbs(entryPrice - w.stopLevel);
   if((w.dir > 0 && w.stopLevel >= entryPrice) || (w.dir < 0 && w.stopLevel <= entryPrice))
   {
      why = "SL方向错误";
      return false;
   }
   if(InpMinSLDistancePips > 0.0 && dist < InpMinSLDistancePips * g_pip)
   {
      why = "止损距离" + Util_P(dist) + " < 最小" + Util_P(InpMinSLDistancePips * g_pip);
      return false;
   }
   double minDist = Util_MinStopDist();
   if(dist <= minDist)
   {
      why = "止损距离" + Util_P(dist) + "不满足经纪商STOPS_LEVEL(" + Util_P(minDist) + ")";
      return false;
   }
   return true;
}

// ST_WAVE_WAITING 的每个 tick 调用；条件满足且守卫通过则开第一单（必带 SL）
bool Entry_TryOpenFirst()
{
   if(!g_wave.valid || g_wave.entered) return false;
   double entryPrice = Wave_EntryRef(g_wave);
   double pct = Wave_RetracePct(g_wave, entryPrice);
   if(pct < InpEntryRetracePct - 1e-9) return false;               // 还没回调到位
   // 到这里 pct 在 [入场%, 窗口上限]（超出窗口已被 Wave_CheckInvalidation 处理）
   if(!Util_DirAllowed(g_wave.dir))
   {
      Log_Throttled(LOG_DEBUG, "GUARD:方向被禁用", "方向被 InpDirectionMode 禁用，只识别不下单", 60);
      return false;
   }
   if(TimeCurrent() < g_nextOpenAttempt) return false;             // 上次下单失败后的冷却
   string why = "";
   if(!Entry_CheckGuards(false, why))
   {
      Log_Throttled(LOG_DEBUG, "GUARD:" + why, "入场被守卫临时拒绝: " + why, 60);
      return false;                                                // 临时拒绝，保持等待
   }
   // 防御：状态不是持仓中却发现本 EA(魔术号+品种)的持仓（例如延迟成交的订单）→ 不新开，按第 9.3 节采纳
   ulong own[];
   if(Pos_Collect(own) > 0)
   {
      Log_Warn("ADOPT", "等待入场时发现本 EA 已有持仓，放弃当前波段并采纳现有持仓");
      Store_RecoverFromPositions();
      return false;
   }
   if(!Entry_ValidateStop(g_wave, entryPrice, why))
   {
      Wave_End(END_SL_TOO_CLOSE, why);
      return false;
   }
   int maxOrders = 0;
   double lot = Size_ComputeLot(g_wave, entryPrice, maxOrders);
   if(lot <= 0.0)
   {
      Wave_End(END_RISK_SKIP, "风险上限/保证金不允许");
      return false;
   }
   // 服务器 TP：按"单笔视角"（均价 = 入场价）先算一个，成交后再按整组均价同步
   double tp = 0.0;
   if(InpUseServerTP)
   {
      if(!Exit_ComputeTP_Pure(InpTPMode, g_wave.dir, entryPrice, g_wave.stopLevel, g_wave.startPrice, g_wave.endPrice, g_wave.range,
                              InpTPFixedPips, InpTPRMultiple, g_pip, _Digits, tp)) tp = 0.0;
   }
   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   datetime tBefore = TimeCurrent();
   bool ok = Trade_Open(g_wave.dir, lot, g_wave.stopLevel, tp, "W" + Util_I((long)g_wave.id) + "_1");
   if(!ok)
   {
      // 下单失败不改变状态，冷却后在后续 tick 重试（受守卫约束）
      g_nextOpenAttempt = (datetime)(TimeCurrent() + 10);
      Log_Write(LOG_ERROR, "TRADE_ERR", "第一单开仓失败，保持等待 id=" + Util_I((long)g_wave.id));
      return false;
   }
   // 成交：冻结波段几何（entered=true 后不再调用 Wave_ExtendEnd）
   g_wave.entered = true;
   g_wave.lot = lot;
   g_wave.maxOrders = maxOrders;
   g_wave.entry1Price = g_lastFillPrice;
   g_wave.ordersOpened = 1;
   g_wave.addK = 0;
   g_wave.trailActive = false;
   g_wave.trailSL = 0.0;
   g_wave.enteredTime = tBefore;                // 取下单前的服务器时间，保证历史成交查询能覆盖本单
   g_state = ST_IN_POSITION;
   g_waveDirty = false;
   g_lastPosCount = 0;
   g_lastAvg = 0.0;
   g_lastVol = 0.0;
   g_lastGroupTP = tp;
   Store_SaveAll();
   Log_Write(LOG_INFO, "ENTRY", "id=" + Util_I((long)g_wave.id) + " dir=" + Util_DirName(g_wave.dir) + " price=" + Util_P(g_wave.entry1Price) +
             " lot=" + Util_D(lot, 2) + " SL=" + Util_P(g_wave.stopLevel) + " TP=" + Util_P(tp) + " retrace=" + Util_D(pct, 2) + "%" +
             " equity=" + Util_D(equity, 2) + " worstCase=" + Util_D(Size_WorstCaseLoss(g_wave, g_wave.entry1Price, lot, maxOrders), 2) +
             " maxOrders=" + Util_I(maxOrders) + " strengthATR=" + Util_D(g_wave.strengthATR, 2) + " ADX=" + Util_D(g_wave.adxAtEnd, 2) +
             " range=" + Util_P(g_wave.range));
   Draw_Arrow(g_wave, 1, g_wave.entry1Price);
   Exit_SyncGroupTP();                          // 按整组均价重算并同步到所有持仓
   Draw_Wave(g_wave);
   return true;
}

//+------------------------------------------------------------------+
//| AddOnManager：每 InpAddStepPips 同手数加仓                       |
//+------------------------------------------------------------------+
// 纯函数：以第一单成交价为基准的等距网格
double Add_NextLevel_Pure(const int dir, const double entry1Price, const int addK, const double stepPrice)
{
   return entry1Price - dir * (addK + 1) * stepPrice;
}

double Add_NextLevel(const SWave &w)
{
   return Add_NextLevel_Pure(w.dir, w.entry1Price, w.addK, InpAddStepPips * g_pip);
}

// ST_IN_POSITION 中每个 tick 调用（在出场判断之后）
void Add_Manage()
{
   if(!g_wave.valid || !g_wave.entered) return;
   if(g_wave.trailActive) return;                                  // 已进入盈利跟踪，不再加仓
   double level = Add_NextLevel(g_wave);
   double refPx = Wave_EntryRef(g_wave);                             // 实际成交价：买用 Ask，卖用 Bid
   bool triggered = (g_wave.dir > 0) ? (refPx <= level) : (refPx >= level);
   if(!triggered) return;
   if(g_wave.ordersOpened >= g_wave.maxOrders)
   {
      Log_Throttled(LOG_DEBUG, "ADD_SKIP:max", "已达风险上限允许的订单数 " + Util_I(g_wave.maxOrders), 300);
      return;
   }
   if(InpMaxAdds > 0 && g_wave.addK >= InpMaxAdds)
   {
      Log_Throttled(LOG_DEBUG, "ADD_SKIP:adds", "已达 InpMaxAdds=" + Util_I(InpMaxAdds), 300);
      return;
   }
   if(TimeCurrent() < g_nextOpenAttempt) return;                   // 上次下单失败后的冷却
   // 与止损的距离（带方向：已越过止损价也不加）
   double distToStop = g_wave.dir * (refPx - g_wave.stopLevel);
   if(distToStop < InpMinAddToStopPips * g_pip)
   {
      Log_Throttled(LOG_DEBUG, "ADD_SKIP:near", "加仓位离止损太近,放弃 refPx=" + Util_P(refPx) + " stop=" + Util_P(g_wave.stopLevel), 60);
      return;
   }
   string why = "";
   if(!Entry_CheckGuards(true, why))                               // 含保证金检查（手数 = g_wave.lot）
   {
      Log_Throttled(LOG_DEBUG, "ADD_SKIP:" + why, "加仓被守卫拒绝: " + why, 60);
      return;
   }
   double tp = 0.0;
   if(InpUseServerTP)
   {
      if(!Exit_ComputeGroupTP(g_wave, tp)) tp = 0.0;
   }
   int orderNo = g_wave.ordersOpened + 1;
   // 底线 R1：加仓手数固定为第一单锁定的 g_wave.lot，不重算、不倍增；SL 与第一单相同
   bool ok = Trade_Open(g_wave.dir, g_wave.lot, g_wave.stopLevel, tp, "W" + Util_I((long)g_wave.id) + "_" + Util_I(orderNo));
   if(!ok)
   {
      g_nextOpenAttempt = (datetime)(TimeCurrent() + 10);
      return;
   }
   g_wave.ordersOpened++;
   // 跳空一次越过多个网格：只加一单，网格序号跳到价格当前所在位置，不补加
   int crossed = (int)MathFloor(MathAbs(g_wave.entry1Price - refPx) / (InpAddStepPips * g_pip) + 1e-9);
   g_wave.addK = g_wave.addK + 1;
   if(crossed > g_wave.addK) g_wave.addK = crossed;
   Store_SaveAll();
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   Log_Write(LOG_INFO, "ADD", "id=" + Util_I((long)g_wave.id) + " k=" + Util_I(g_wave.addK) + " trigger=" + Util_P(level) +
             " price=" + Util_P(g_lastFillPrice) + " lot=" + Util_D(g_wave.lot, 2) + " SL=" + Util_P(g_wave.stopLevel) +
             " orders=" + Util_I(g_wave.ordersOpened) + " avg=" + Util_P(avg) + " totalVol=" + Util_D(vol, 2));
   Draw_Arrow(g_wave, g_wave.ordersOpened, g_lastFillPrice);
   Exit_SyncGroupTP();                                             // 加仓后均价变化，必须重算整组止盈
}

//+------------------------------------------------------------------+
//| ExitManager：止盈、软止损、移动止损、整组平仓                    |
//+------------------------------------------------------------------+
// 纯函数：按整组均价计算止盈价；TP_NONE / TP_TRAILING 返回 false
bool Exit_ComputeTP_Pure(const ENUM_TP_MODE mode, const int dir, const double avg, const double stopLevel, const double startPrice,
                         const double endPrice, const double range, const double fixedPips, const double rMult, const double pip,
                         const int dg, double &tpPrice)
{
   tpPrice = 0.0;
   switch(mode)
   {
      case TP_FIXED_PIPS:    tpPrice = avg + dir * fixedPips * pip;                break;
      case TP_R_MULTIPLE:    tpPrice = avg + dir * rMult * MathAbs(avg - stopLevel); break;
      case TP_SWING_EXTREME: tpPrice = endPrice;                                   break;
      case TP_FIB_1272:      tpPrice = startPrice + dir * 1.272 * range;           break;
      case TP_FIB_1618:      tpPrice = startPrice + dir * 1.618 * range;           break;
      default:               return false;
   }
   tpPrice = NormalizeDouble(tpPrice, dg);
   return true;
}

// 整组止盈价。safe-mode 下依赖波段几何的模式（SWING_EXTREME / FIB）不可用 → 返回 false
bool Exit_ComputeGroupTP(const SWave &w, double &tpPrice)
{
   tpPrice = 0.0;
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(cnt == 0 || avg <= 0.0) return false;
   if(g_safeMode && (InpTPMode == TP_SWING_EXTREME || InpTPMode == TP_FIB_1272 || InpTPMode == TP_FIB_1618)) return false;
   return Exit_ComputeTP_Pure(InpTPMode, w.dir, avg, w.stopLevel, w.startPrice, w.endPrice, w.range, InpTPFixedPips, InpTPRMultiple, g_pip, _Digits, tpPrice);
}

// 把整组止盈价写入每笔持仓的服务器 TP（InpUseServerTP）；不满足最小距离时不写，仅靠软判断
void Exit_SyncGroupTP()
{
   g_lastTPSync = TimeCurrent();
   if(!InpUseServerTP || !g_wave.valid || !g_wave.entered) return;
   double tp = 0.0;
   if(!Exit_ComputeGroupTP(g_wave, tp)) return;
   g_lastGroupTP = tp;
   if(!Util_RefreshTick()) return;
   double dist = (g_wave.dir > 0) ? (tp - g_tick.bid) : (g_tick.ask - tp);
   if(dist <= Util_MinStopDist()) return;
   ulong tickets[];
   int n = Pos_Collect(tickets);
   for(int i = 0; i < n; i++)
   {
      if(!PositionSelectByTicket(tickets[i])) continue;
      double curTP = PositionGetDouble(POSITION_TP);
      double curSL = PositionGetDouble(POSITION_SL);
      if(curSL <= 0.0) continue;                                   // 缺 SL 的先由 Exit_EnsureStops 修复
      if(MathAbs(curTP - tp) > _Point / 2.0) Trade_ModifySLTP(tickets[i], curSL, tp);
   }
   Draw_TPLine(g_wave, tp);
}

// 缺 SL 保护（底线 R2）：本 EA 持仓 sl==0 → 立即补上；补不上就平仓
void Exit_EnsureStops(const SWave &w)
{
   double want = w.stopLevel;
   if(w.trailActive && w.trailSL > 0.0) want = w.trailSL;
   ulong tickets[];
   int n = Pos_Collect(tickets);
   for(int i = 0; i < n; i++)
   {
      if(!PositionSelectByTicket(tickets[i])) continue;
      double curSL = PositionGetDouble(POSITION_SL);
      if(curSL > 0.0) continue;
      double curTP = PositionGetDouble(POSITION_TP);
      bool fixedOK = false;
      if(want > 0.0) fixedOK = Trade_ModifySLTP(tickets[i], want, curTP);
      if(fixedOK)
      {
         Log_Warn("STOP", "持仓缺 SL，已补上 ticket=" + Util_I((long)tickets[i]) + " SL=" + Util_P(want));
      }
      else
      {
         Log_Write(LOG_ERROR, "STOP", "持仓缺 SL 且无法补上 → 平仓 ticket=" + Util_I((long)tickets[i]));
         Trade_Close(tickets[i]);
      }
   }
}

// TP_TRAILING：盈利达到启动点数后跟踪；只收紧不放松，永远不比硬止损差
void Exit_UpdateTrailing(SWave &w)
{
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(cnt == 0 || avg <= 0.0) return;
   double price = (w.dir > 0) ? g_tick.bid : g_tick.ask;
   double profitDist = w.dir * (price - avg);
   if(!w.trailActive && profitDist >= InpTrailStartPips * g_pip)
   {
      w.trailActive = true;
      w.trailSL = 0.0;
      Log_Write(LOG_INFO, "TRAIL_ON", "id=" + Util_I((long)w.id) + " price=" + Util_P(price) + " avg=" + Util_P(avg) +
                " profitPips=" + Util_D(profitDist / g_pip, 1));
      Store_SaveAll();
   }
   if(!w.trailActive) return;
   double cand = NormalizeDouble(price - w.dir * InpTrailDistPips * g_pip, _Digits);
   double baseSL = w.stopLevel;                                      // 比较基准：现有 trailSL 与硬止损中较紧者
   if(w.trailSL > 0.0)
   {
      if(w.dir > 0) baseSL = MathMax(w.trailSL, w.stopLevel);
      else          baseSL = (w.stopLevel > 0.0) ? MathMin(w.trailSL, w.stopLevel) : w.trailSL;
   }
   // 选择：首次设置只要优于基准即可；之后每次至少收紧 1 pip 才移动，避免每个 tick 改单/写 GV
   double minStep = (w.trailSL > 0.0) ? g_pip : (_Point / 2.0);
   bool better = false;
   if(baseSL <= 0.0) better = true;
   else if(w.dir > 0) better = (cand >= baseSL + minStep);
   else               better = (cand <= baseSL - minStep);
   if(!better) return;
   if(MathAbs(price - cand) <= Util_MinStopDist()) return;         // 不满足 STOPS_LEVEL / FREEZE_LEVEL
   w.trailSL = cand;
   ulong tickets[];
   int n = Pos_Collect(tickets);
   for(int i = 0; i < n; i++)
   {
      if(!PositionSelectByTicket(tickets[i])) continue;
      double curTP = PositionGetDouble(POSITION_TP);
      Trade_ModifySLTP(tickets[i], cand, curTP);                   // TP 保持
   }
   Store_SaveAll();
   Log_Write(LOG_DEBUG, "TRAIL_MOVE", "id=" + Util_I((long)w.id) + " price=" + Util_P(price) + " trailSL=" + Util_P(cand));
}

// 整组平仓（逐笔、带重试）。有残留则 g_closing=true，下个 tick 继续；全部平掉后结束波段
bool Exit_CloseAll(const ENUM_WAVE_END_REASON reason, const string msg)
{
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   g_closing = true;
   g_closeReason = reason;
   g_closeMsg = msg;
   ulong tickets[];
   int n = Pos_Collect(tickets);
   for(int i = n - 1; i >= 0; i--) Trade_Close(tickets[i]);
   int remain = Pos_Collect(tickets);
   if(remain > 0)
   {
      g_nextCloseRetry = (datetime)(TimeCurrent() + 2);
      Log_Write(LOG_ERROR, "CLOSE_ALL", "整组平仓有残留 " + Util_I(remain) + " 笔，下个 tick 重试 reason=" + EnumToString(reason));
      return false;
   }
   g_closing = false;
   Util_RefreshTick();
   double pnl = 0.0, outPrice = 0.0;
   ENUM_DEAL_REASON dr = DEAL_REASON_CLIENT;
   bool found = false;
   Hist_Summary(g_wave.enteredTime, pnl, outPrice, dr, found);
   Log_Write(LOG_INFO, "CLOSE_ALL", "reason=" + EnumToString(reason) + " msg=" + msg + " avg=" + Util_P(avg) + " vol=" + Util_D(vol, 2) +
             " closePrice=" + Util_P(outPrice) + " realizedPnL=" + Util_D(pnl, 2));
   if(reason == END_STOPPED)
      Log_Write(LOG_INFO, "STOP", "触发方式=软判断 计划止损价=" + Util_P(g_wave.stopLevel) + " 实际平仓价=" + Util_P(outPrice) +
                " 整组盈亏=" + Util_D(pnl, 2));
   else if(reason == END_TAKE_PROFIT)
      Log_Write(LOG_INFO, "TP", "模式=" + EnumToString(InpTPMode) + " 触发方式=软判断 止盈价=" + Util_P(g_lastGroupTP) + " 平仓价=" + Util_P(outPrice) +
                " 均价=" + Util_P(avg) + " 整组盈亏=" + Util_D(pnl, 2));
   Wave_End(reason, msg);
   return true;
}

// 持仓全部消失（服务器 SL/TP 成交或手动平仓）：用历史成交的 DEAL_REASON 判断原因
void Exit_OnPositionsGone()
{
   double pnl = 0.0, outPrice = 0.0;
   ENUM_DEAL_REASON dr = DEAL_REASON_CLIENT;
   bool found = false;
   Hist_Summary(g_wave.enteredTime, pnl, outPrice, dr, found);
   ENUM_WAVE_END_REASON reason = END_MANUAL;
   if(found && dr == DEAL_REASON_SL) reason = g_wave.trailActive ? END_TRAIL : END_STOPPED;   // 选择：trail 生效后的服务器 SL 记为 END_TRAIL
   else if(found && dr == DEAL_REASON_TP) reason = END_TAKE_PROFIT;
   string drName = found ? EnumToString(dr) : "未找到出场成交";
   Log_Write(LOG_INFO, "POSITIONS_GONE", "by server/manual: dealReason=" + drName + " → " + EnumToString(reason) +
             " closePrice=" + Util_P(outPrice) + " realizedPnL=" + Util_D(pnl, 2));
   if(reason == END_STOPPED || reason == END_TRAIL)
      Log_Write(LOG_INFO, "STOP", "触发方式=服务器SL 计划止损价=" + Util_P(g_wave.trailActive ? g_wave.trailSL : g_wave.stopLevel) +
                " 实际平仓价=" + Util_P(outPrice) + " 均价=" + Util_P(g_lastAvg) + " 手数=" + Util_D(g_lastVol, 2) + " 整组盈亏=" + Util_D(pnl, 2));
   else if(reason == END_TAKE_PROFIT)
      Log_Write(LOG_INFO, "TP", "模式=" + EnumToString(InpTPMode) + " 触发方式=服务器TP 止盈价=" + Util_P(g_lastGroupTP) + " 平仓价=" + Util_P(outPrice) +
                " 均价=" + Util_P(g_lastAvg) + " 整组盈亏=" + Util_D(pnl, 2));
   Wave_End(reason, "持仓已全部消失 dealReason=" + drName);
}

// ST_IN_POSITION 中每个 tick 调用：先出场判断（止损优先于止盈）
void Exit_Manage()
{
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(cnt == 0)
   {
      // 刚下单且历史里还没有出场成交：订单可能只是 PLACED 尚未成交，给 10 秒宽限再判定"持仓消失"
      if((long)(TimeCurrent() - g_wave.enteredTime) < 10 && g_lastAvg <= 0.0)
      {
         double pnl0 = 0.0, px0 = 0.0;
         ENUM_DEAL_REASON dr0 = DEAL_REASON_CLIENT;
         bool found0 = false;
         Hist_Summary(g_wave.enteredTime, pnl0, px0, dr0, found0);
         if(!found0) return;
      }
      Exit_OnPositionsGone();
      return;
   }
   g_lastAvg = avg;
   g_lastVol = vol;
   // 内部计数与实际不符：以实际持仓为准（仅对冲账户有意义）
   if(g_isHedging && cnt > g_wave.ordersOpened)
   {
      Log_Warn("RECOVER", "持仓数 " + Util_I(cnt) + " 大于内部计数 " + Util_I(g_wave.ordersOpened) + "，已校正");
      g_wave.ordersOpened = cnt;
      Store_SaveAll();
   }
   double bid = g_tick.bid;
   double ask = g_tick.ask;
   double eps = _Point / 2.0;
   // (b) 软止损（服务器 SL 之外的保险）
   bool stopHit = false;
   if(g_wave.stopLevel > 0.0)
      stopHit = (g_wave.dir > 0) ? (bid <= g_wave.stopLevel + eps) : (ask >= g_wave.stopLevel - eps);
   if(stopHit)
   {
      Exit_CloseAll(END_STOPPED, "软止损触发 stopRef=" + Util_P(Wave_StopRef(g_wave)) + " stopLevel=" + Util_P(g_wave.stopLevel));
      return;
   }
   // (a) 缺 SL 保护（价格未越过止损价时才补；已越过则上面的软止损直接整组平仓）
   Exit_EnsureStops(g_wave);
   // SL/TP 残缺同步：持仓数变化时立即同步，否则每 60 秒复核一次（不是每个 tick 改单）
   if(cnt != g_lastPosCount || (long)(TimeCurrent() - g_lastTPSync) >= 60)
   {
      g_lastPosCount = cnt;
      Exit_SyncGroupTP();
   }
   // (c) 止盈
   if(InpTPMode == TP_TRAILING)
   {
      Exit_UpdateTrailing(g_wave);
      if(g_wave.trailActive && g_wave.trailSL > 0.0)
      {
         bool trailHit = (g_wave.dir > 0) ? (bid <= g_wave.trailSL + eps) : (ask >= g_wave.trailSL - eps);
         if(trailHit)
         {
            Exit_CloseAll(END_TRAIL, "移动止损触发 trailSL=" + Util_P(g_wave.trailSL));
            return;
         }
      }
   }
   else
   {
      double tp = 0.0;
      if(Exit_ComputeGroupTP(g_wave, tp))
      {
         g_lastGroupTP = tp;
         bool hit = (g_wave.dir > 0) ? (bid >= tp - eps) : (ask <= tp + eps);
         if(hit)
         {
            Exit_CloseAll(END_TAKE_PROFIT, "整组止盈 tp=" + Util_P(tp) + " avg=" + Util_P(avg));
            return;
         }
      }
   }
   // (d) 周末/日亏损平仓由 RiskGuard 调用 Exit_CloseAll
}

// 采纳现有持仓：优先从 GV 恢复；失败则 safe-mode（禁止再加仓）
bool Store_RecoverFromPositions()
{
   ulong tickets[];
   int n = Pos_Collect(tickets);
   if(n <= 0) return false;
   int posDir = 0;
   bool mixed = false;
   double maxVol = 0.0;
   double tightSL = 0.0;                          // 最紧的 SL（买：最高；卖：最低）
   datetime earliest = 0;
   double earliestPrice = 0.0;
   for(int i = 0; i < n; i++)
   {
      if(!PositionSelectByTicket(tickets[i])) continue;
      int d = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? 1 : -1;
      if(posDir == 0) posDir = d;
      else if(posDir != d) mixed = true;
      double v = PositionGetDouble(POSITION_VOLUME);
      if(v > maxVol) maxVol = v;
      double sl = PositionGetDouble(POSITION_SL);
      if(sl > 0.0)
      {
         if(tightSL <= 0.0) tightSL = sl;
         else if(d > 0) tightSL = MathMax(tightSL, sl);
         else           tightSL = MathMin(tightSL, sl);
      }
      datetime pt = (datetime)PositionGetInteger(POSITION_TIME);
      if(earliest == 0 || pt < earliest)
      {
         earliest = pt;
         earliestPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      }
   }
   if(mixed || posDir == 0)
   {
      // 持仓方向混乱：不采纳，进入只读状态，需要人工处理（第 9.3 节）
      g_readOnly = true;
      g_wave.valid = false;
      g_state = ST_SCAN;
      Log_Write(LOG_ERROR, "ADOPT", "本 EA 持仓方向混乱(同时有多空)，不采纳，进入只读状态(不开新单/不管理)，请人工处理");
      return false;
   }
   bool loaded = Store_LoadAll();
   if(loaded && g_wave.valid && g_wave.entered && g_wave.dir == posDir && g_wave.stopLevel > 0.0)
   {
      // 校验：每笔持仓的 SL ≈ 波段止损价（或已生效的 trailSL）；缺 SL(=0) 的稍后由 Exit_EnsureStops 补上
      bool slOK = true;
      double tol = 2.0 * _Point;
      for(int j = 0; j < n; j++)
      {
         if(!PositionSelectByTicket(tickets[j])) continue;
         double sl2 = PositionGetDouble(POSITION_SL);
         if(sl2 <= 0.0) continue;
         bool matchHard  = (MathAbs(sl2 - g_wave.stopLevel) <= tol);
         bool matchTrail = (g_wave.trailActive && g_wave.trailSL > 0.0 && MathAbs(sl2 - g_wave.trailSL) <= tol);
         if(!matchHard && !matchTrail) { slOK = false; break; }
      }
      if(slOK)
      {
         g_state = ST_IN_POSITION;
         if(g_isHedging && n > g_wave.ordersOpened) g_wave.ordersOpened = n;
         Log_Write(LOG_INFO, "RECOVER", "RECOVER from GV: id=" + Util_I((long)g_wave.id) + " dir=" + Util_DirName(g_wave.dir) +
                   " positions=" + Util_I(n) + " ordersOpened=" + Util_I(g_wave.ordersOpened) + " lot=" + Util_D(g_wave.lot, 2) +
                   " stopLevel=" + Util_P(g_wave.stopLevel) + (g_safeMode ? " (safe-mode)" : ""));
         return true;
      }
   }
   // GV 丢失或不一致：采纳持仓但没有波段几何 → safe-mode（boundary / 日状态若已读出则保留）
   ZeroMemory(g_wave);
   g_wave.valid = true;
   g_wave.entered = true;
   g_wave.id = g_nextWaveId;
   g_nextWaveId++;
   g_wave.dir = posDir;
   g_wave.lot = maxVol;
   g_wave.stopLevel = tightSL;
   g_wave.entry1Price = earliestPrice;
   g_wave.ordersOpened = n;
   g_wave.maxOrders = n;                          // safe-mode：禁止再加仓
   g_wave.enteredTime = earliest;
   g_wave.lockedTime = earliest;
   g_safeMode = true;
   g_state = ST_IN_POSITION;
   Log_Warn("ADOPT", "ADOPT positions in safe-mode (no add-ons): dir=" + Util_DirName(posDir) + " positions=" + Util_I(n) +
            " maxLot=" + Util_D(maxVol, 2) + " stopLevel=" + Util_P(tightSL) + " firstPrice=" + Util_P(earliestPrice));
   if(InpTPMode == TP_SWING_EXTREME || InpTPMode == TP_FIB_1272 || InpTPMode == TP_FIB_1618)
      Log_Warn("ADOPT", "缺波段终点，" + EnumToString(InpTPMode) + " 不可用：不设止盈，只靠 SL");
   if(tightSL <= 0.0)
   {
      // 所有持仓都没有 SL，也没有可用的止损价 → 平仓（第 9.3 节）
      Log_Write(LOG_ERROR, "ADOPT", "采纳的持仓全部缺 SL 且无法确定止损价 → 整组平仓");
      Exit_CloseAll(END_MANUAL, "采纳的持仓缺SL且无止损价");
      return (g_state == ST_IN_POSITION);
   }
   Store_SaveAll();
   return true;
}

//+------------------------------------------------------------------+
//| ChartDrawer：图表对象（前缀 TP37_）与状态面板                    |
//+------------------------------------------------------------------+
string Draw_Prefix(const ulong id)
{
   return "TP37_W" + IntegerToString((long)id) + "_";
}

void Draw_Line(const string name, const datetime t1, const double p1, const datetime t2, const double p2, const color clr,
               const int width, const ENUM_LINE_STYLE style, const bool ray, const string text)
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_TREND, 0, t1, p1, t2, p2);
   else
   {
      ObjectMove(0, name, 0, t1, p1);
      ObjectMove(0, name, 1, t2, p2);
   }
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
   ObjectSetInteger(0, name, OBJPROP_STYLE, style);
   ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, ray);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetString(0, name, OBJPROP_TOOLTIP, text);
}

void Draw_Text(const string name, const datetime t, const double p, const string text, const color clr)
{
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, OBJ_TEXT, 0, t, p);
   else ObjectMove(0, name, 0, t, p);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
   ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT_LOWER);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

// 入场/加仓箭头 ..._ENTRYARROW_<n>
void Draw_Arrow(const SWave &w, const int orderNo, const double price)
{
   if(!g_drawEnabled) return;
   string name = Draw_Prefix(w.id) + "ENTRYARROW_" + IntegerToString(orderNo);
   ENUM_OBJECT ot = (w.dir > 0) ? OBJ_ARROW_BUY : OBJ_ARROW_SELL;
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, ot, 0, TimeCurrent(), price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, InpColorEntry);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

// 止盈价虚线 ..._TP
void Draw_TPLine(const SWave &w, const double tp)
{
   if(!g_drawEnabled || tp <= 0.0) return;
   datetime t0 = (w.enteredTime > 0) ? w.enteredTime : TimeCurrent();
   datetime t1 = (datetime)(t0 + PeriodSeconds(InpTimeframe));
   Draw_Line(Draw_Prefix(w.id) + "TP", t0, tp, t1, tp, clrOrange, 1, STYLE_DASH, true, "止盈 " + Util_P(tp));
}

// 创建/更新当前波段对象：波段连线、入场线、止损线（及文字）
void Draw_Wave(const SWave &w)
{
   if(!g_drawEnabled || !w.valid) return;
   string pre = Draw_Prefix(w.id);
   int ps = PeriodSeconds(InpTimeframe);
   if(!g_safeMode && w.range > 0.0)
   {
      Draw_Line(pre + "SWING", w.startTime, w.startPrice, w.endTime, w.endPrice, InpColorSwing, 2, STYLE_SOLID, false,
                "W" + IntegerToString((long)w.id) + " " + Util_DirName(w.dir) + " range=" + Util_P(w.range));
      string et = Util_D(InpEntryRetracePct, 0) + "% 入场 " + Util_P(w.entryLevel);
      datetime te = (datetime)(w.endTime + ps);
      Draw_Line(pre + "ENTRY", w.endTime, w.entryLevel, te, w.entryLevel, InpColorEntry, 1, STYLE_SOLID, true, et);
      Draw_Text(pre + "ENTRYTXT", w.endTime, w.entryLevel, et, InpColorEntry);
   }
   if(w.stopLevel > 0.0)
   {
      datetime t0 = (w.endTime > 0) ? w.endTime : w.enteredTime;
      datetime t1 = (datetime)(t0 + ps);
      string st = Util_D(InpStopRetracePct, 0) + "% 止损 " + Util_P(w.stopLevel);
      Draw_Line(pre + "STOP", t0, w.stopLevel, t1, w.stopLevel, InpColorStop, 1, STYLE_SOLID, true, st);
      Draw_Text(pre + "STOPTXT", t0, w.stopLevel, st, InpColorStop);
   }
}

// 波段结束：该波段的线改灰、截断射线、末端标注结束原因；只保留最近 20 个波段的对象
void Draw_MarkWaveEnded(const SWave &w, const ENUM_WAVE_END_REASON r)
{
   if(!g_drawEnabled) return;
   string pre = Draw_Prefix(w.id);
   datetime tNow = TimeCurrent();
   int total = ObjectsTotal(0, -1, -1);
   for(int i = total - 1; i >= 0; i--)
   {
      string name = ObjectName(0, i, -1, -1);
      if(StringFind(name, "TP37_W") != 0) continue;
      if(StringFind(name, pre) == 0)
      {
         ObjectSetInteger(0, name, OBJPROP_COLOR, clrGray);
         if(name == pre + "ENTRY" || name == pre + "STOP" || name == pre + "TP")
         {
            double lp = ObjectGetDouble(0, name, OBJPROP_PRICE, 0);
            ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
            ObjectMove(0, name, 1, tNow, lp);
         }
         continue;
      }
      // 更旧波段的对象：id + 20 <= 当前 id 的删除
      string rest = StringSubstr(name, 6);
      int us = StringFind(rest, "_");
      if(us <= 0) continue;
      long oid = StringToInteger(StringSubstr(rest, 0, us));
      if(oid + 20 <= (long)w.id) ObjectDelete(0, name);
   }
   double py = (w.stopLevel > 0.0) ? w.stopLevel : w.entry1Price;
   if(py > 0.0) Draw_Text(pre + "ENDTXT", tNow, py, "W" + IntegerToString((long)w.id) + " " + EnumToString(r), clrGray);
}

// Comment() 状态面板
void Draw_Panel()
{
   if(!g_panelEnabled) return;
   string s = "TrendPullback37  " + _Symbol + "  " + EnumToString(InpTimeframe) + "\n";
   s += "状态: " + EnumToString(g_state);
   if(g_haltedToday) s += "  [HALT 当日停止]";
   if(g_safeMode)    s += "  [SAFE-MODE 不加仓]";
   if(g_readOnly)    s += "  [只读: 持仓方向混乱]";
   if(g_closing)     s += "  [整组平仓中]";
   s += "\n";
   if(g_wave.valid)
   {
      s += "波段 W" + IntegerToString((long)g_wave.id) + " " + Util_DirName(g_wave.dir);
      if(!g_safeMode)
      {
         s += "  起点 " + Util_P(g_wave.startPrice) + " @" + Util_T(g_wave.startTime) + "  终点 " + Util_P(g_wave.endPrice) + " @" + Util_T(g_wave.endTime) + "\n";
         s += "幅度 " + Util_P(g_wave.range) + "  强度 " + Util_D(g_wave.strengthATR, 2) + "×ATR  ADX " + Util_D(g_wave.adxAtEnd, 1) + "\n";
         s += "入场位 " + Util_P(g_wave.entryLevel) + "  止损位 " + Util_P(g_wave.stopLevel);
         if(g_tickValid) s += "  当前回调 " + Util_D(Wave_RetracePct(g_wave, Wave_StopRef(g_wave)), 1) + "%";
         s += "\n";
      }
      else s += "  (采纳持仓, 无波段几何)  止损位 " + Util_P(g_wave.stopLevel) + "\n";
   }
   else s += "波段: 无\n";
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   s += "订单数 " + IntegerToString(g_wave.valid ? g_wave.ordersOpened : 0) + "  持仓 " + IntegerToString(cnt) + "  总手数 " + Util_D(vol, 2) +
        "  均价 " + Util_P(avg) + "  浮盈亏 " + Util_D(fl, 2) + "\n";
   double dayPct = 0.0;
   if(g_dayStartEquity > 0.0) dayPct = (AccountInfoDouble(ACCOUNT_EQUITY) - g_dayStartEquity) / g_dayStartEquity * 100.0;
   s += "今日盈亏 " + Util_D(dayPct, 2) + "%  HALT: " + (g_haltedToday ? "是" : "否") + "\n";
   s += "最近一次结束原因: " + EnumToString(g_lastEndReason) + "\n";
   Comment(s);
}

// 删除 TP37_ 前缀对象：all=true 全部；否则只删当前波段的
void Draw_Clear(const bool all)
{
   if(all) ObjectsDeleteAll(0, "TP37_");
   else if(g_wave.valid) ObjectsDeleteAll(0, Draw_Prefix(g_wave.id));
}

//+------------------------------------------------------------------+
//| SelfTest：第 12 节 14 个自测向量（纯函数，不依赖终端状态）       |
//+------------------------------------------------------------------+
bool ST_Near(const double a, const double b, const double tol)
{
   return (MathAbs(a - b) <= tol);
}

void ST_Report(const string name, const bool cond, const string detail, int &passed, int &total)
{
   total++;
   if(cond) passed++;
   Log_Emit("INFO", "SELFTEST", name + (cond ? " PASS " : " FAIL ") + detail);
}

bool SelfTest_All()
{
   int passed = 0, total = 0;
   // 固定测试条件（与输入参数当前值无关）
   const double tPip      = 0.10;
   const double tStep     = 50.0 * tPip;        // 50 pip = $5
   const double tMinAdd   = 5.0 * tPip;         // 5 pip = $0.5
   const double tUsd      = 100.0;              // 每手每 $1 的价值
   const double tSpread   = 0.0;
   const double tVolStep  = 0.01;
   const double tVolMin   = 0.01;
   const double tVolMax   = 5.0;                // InpMaxLot = 5
   const int    tMaxOpen  = 10;
   const int    tMaxAdds  = 0;
   const int    tDg       = 2;
   const double tol       = 0.005;

   // S1 上涨波段 3400→3600
   double upRange = 0.0, upEntry = 0.0, upStop = 0.0;
   Wave_Recompute_Pure(1, 3400.0, 3600.0, 37.0, 45.0, 0.0, tPip, tDg, upRange, upEntry, upStop);
   ST_Report("S1", ST_Near(upRange, 200.0, 1e-9) && ST_Near(upEntry, 3526.00, tol) && ST_Near(upStop, 3510.00, tol),
             "range=" + DoubleToString(upRange, 2) + " entry=" + DoubleToString(upEntry, 2) + " stop=" + DoubleToString(upStop, 2) +
             " (期望 200 / 3526.00 / 3510.00)", passed, total);

   // S2 下跌波段 3600→3400
   double dnRange = 0.0, dnEntry = 0.0, dnStop = 0.0;
   Wave_Recompute_Pure(-1, 3600.0, 3400.0, 37.0, 45.0, 0.0, tPip, tDg, dnRange, dnEntry, dnStop);
   ST_Report("S2", ST_Near(dnRange, 200.0, 1e-9) && ST_Near(dnEntry, 3474.00, tol) && ST_Near(dnStop, 3490.00, tol),
             "range=" + DoubleToString(dnRange, 2) + " entry=" + DoubleToString(dnEntry, 2) + " stop=" + DoubleToString(dnStop, 2) +
             " (期望 200 / 3474.00 / 3490.00)", passed, total);

   // S3 上涨波段回调%
   double r1 = Wave_RetracePct_Pure(1, 3600.0, upRange, 3526.0);
   double r2 = Wave_RetracePct_Pure(1, 3600.0, upRange, 3510.0);
   double r3 = Wave_RetracePct_Pure(1, 3600.0, upRange, 3600.0);
   ST_Report("S3", ST_Near(r1, 37.0, 1e-6) && ST_Near(r2, 45.0, 1e-6) && ST_Near(r3, 0.0, 1e-6),
             DoubleToString(r1, 4) + " / " + DoubleToString(r2, 4) + " / " + DoubleToString(r3, 4) + " (期望 37 / 45 / 0)", passed, total);

   // S4 下跌波段回调%
   double r4 = Wave_RetracePct_Pure(-1, 3400.0, dnRange, 3474.0);
   ST_Report("S4", ST_Near(r4, 37.0, 1e-6), DoubleToString(r4, 4) + " (期望 37)", passed, total);

   // S5 手数：净值 10000, LPE_100
   double l5 = Size_NormalizeVolume_Pure(Size_RawLotByEquity_Pure(10000.0, 100.0), tVolStep, tVolMin, tVolMax, true);
   ST_Report("S5", ST_Near(l5, 1.00, 1e-9), DoubleToString(l5, 2) + " (期望 1.00)", passed, total);

   // S6 手数：(10000,300) / (950,100) / (50,100)
   double l6a = Size_NormalizeVolume_Pure(Size_RawLotByEquity_Pure(10000.0, 300.0), tVolStep, tVolMin, tVolMax, true);
   double l6b = Size_NormalizeVolume_Pure(Size_RawLotByEquity_Pure(950.0, 100.0), tVolStep, tVolMin, tVolMax, true);
   double l6c = Size_NormalizeVolume_Pure(Size_RawLotByEquity_Pure(50.0, 100.0), tVolStep, tVolMin, tVolMax, true);
   ST_Report("S6", ST_Near(l6a, 0.33, 1e-9) && ST_Near(l6b, 0.09, 1e-9) && ST_Near(l6c, 0.01, 1e-9),
             DoubleToString(l6a, 2) + " / " + DoubleToString(l6b, 2) + " / " + DoubleToString(l6c, 2) + " (期望 0.33 / 0.09 / 0.01)", passed, total);

   // S7 计划订单数
   int p7 = Size_PlannedOrders_Pure(1, 3526.0, upStop, tStep, tMinAdd, tMaxAdds, tMaxOpen);
   ST_Report("S7", p7 == 4, IntegerToString(p7) + " (期望 4)", passed, total);

   // S8 最坏亏损
   double w8 = Size_WorstCaseLoss_Pure(1, 3526.0, upStop, 1.00, 4, tStep, tUsd, tSpread);
   ST_Report("S8", ST_Near(w8, 3400.00, 0.01), DoubleToString(w8, 2) + " (期望 3400.00)", passed, total);

   // S9 风险上限缩放：净值 10000，上限 10%
   int mo9 = 0;
   double w9 = 0.0;
   double l9 = Size_ComputeLot_Pure(1, 3526.0, upStop, 1.00, 4, 10000.0, 10.0, tStep, tUsd, tSpread, tVolStep, tVolMin, 100.0, mo9, w9);
   ST_Report("S9", ST_Near(l9, 0.29, 1e-9) && ST_Near(w9, 986.00, 0.01) && w9 <= 1000.0 && mo9 == 4,
             "lot=" + DoubleToString(l9, 2) + " worst=" + DoubleToString(w9, 2) + " maxOrders=" + IntegerToString(mo9) +
             " (期望 0.29 / 986.00 / 4)", passed, total);

   // S10 加仓位（上涨）
   double a0 = Add_NextLevel_Pure(1, 3526.0, 0, tStep);
   double a1 = Add_NextLevel_Pure(1, 3526.0, 1, tStep);
   double a2 = Add_NextLevel_Pure(1, 3526.0, 2, tStep);
   ST_Report("S10", ST_Near(a0, 3521.00, tol) && ST_Near(a1, 3516.00, tol) && ST_Near(a2, 3511.00, tol),
             DoubleToString(a0, 2) + " / " + DoubleToString(a1, 2) + " / " + DoubleToString(a2, 2) + " (期望 3521 / 3516 / 3511)", passed, total);

   // S11 加仓位（下跌）
   double a3 = Add_NextLevel_Pure(-1, 3474.0, 0, tStep);
   ST_Report("S11", ST_Near(a3, 3479.00, tol), DoubleToString(a3, 2) + " (期望 3479.00)", passed, total);

   // S12 止盈价：S1 波段，组均价 3518.5
   double tpA = 0.0, tpB = 0.0, tpC = 0.0, tpD = 0.0, tpE = 0.0, tpF = 0.0;
   bool okA = Exit_ComputeTP_Pure(TP_FIXED_PIPS,    1, 3518.5, upStop, 3400.0, 3600.0, upRange, 100.0, 1.5, tPip, tDg, tpA);
   bool okB = Exit_ComputeTP_Pure(TP_R_MULTIPLE,    1, 3518.5, upStop, 3400.0, 3600.0, upRange, 100.0, 1.5, tPip, tDg, tpB);
   bool okC = Exit_ComputeTP_Pure(TP_SWING_EXTREME, 1, 3518.5, upStop, 3400.0, 3600.0, upRange, 100.0, 1.5, tPip, tDg, tpC);
   bool okD = Exit_ComputeTP_Pure(TP_FIB_1272,      1, 3518.5, upStop, 3400.0, 3600.0, upRange, 100.0, 1.5, tPip, tDg, tpD);
   bool okE = Exit_ComputeTP_Pure(TP_FIB_1618,      1, 3518.5, upStop, 3400.0, 3600.0, upRange, 100.0, 1.5, tPip, tDg, tpE);
   bool okF = Exit_ComputeTP_Pure(TP_NONE,          1, 3518.5, upStop, 3400.0, 3600.0, upRange, 100.0, 1.5, tPip, tDg, tpF);
   ST_Report("S12", okA && okB && okC && okD && okE && !okF && ST_Near(tpA, 3528.50, tol) && ST_Near(tpB, 3531.25, tol) &&
             ST_Near(tpC, 3600.00, tol) && ST_Near(tpD, 3654.40, tol) && ST_Near(tpE, 3723.60, tol),
             DoubleToString(tpA, 2) + " / " + DoubleToString(tpB, 2) + " / " + DoubleToString(tpC, 2) + " / " + DoubleToString(tpD, 2) + " / " +
             DoubleToString(tpE, 2) + " (期望 3528.50 / 3531.25 / 3600.00 / 3654.40 / 3723.60)", passed, total);

   // S13 新闻窗口解析
   datetime nf[], nt[];
   bool okN = Guard_ParseNewsWindows("2026.12.11 15:25-15:45;2026.12.17 21:55-22:30", nf, nt);
   bool s13 = okN && ArraySize(nf) == 2 && ArraySize(nt) == 2;
   if(s13)
      s13 = (nf[0] == D'2026.12.11 15:25' && nt[0] == D'2026.12.11 15:45' && nf[1] == D'2026.12.17 21:55' && nt[1] == D'2026.12.17 22:30');
   datetime bf[], bt[];
   bool okBad = Guard_ParseNewsWindows("abc", bf, bt);
   s13 = s13 && !okBad;
   ST_Report("S13", s13, "windows=" + IntegerToString(ArraySize(nf)) + " badParsed=" + (okBad ? "true" : "false") +
             " (期望 2 个窗口且 \"abc\" 解析失败)", passed, total);

   // S14 手数取整：0.2999 / 0.30 / 7.0（上限 5）
   double n1 = Size_NormalizeVolume_Pure(0.2999, tVolStep, tVolMin, tVolMax, true);
   double n2 = Size_NormalizeVolume_Pure(0.30,   tVolStep, tVolMin, tVolMax, true);
   double n3 = Size_NormalizeVolume_Pure(7.0,    tVolStep, tVolMin, tVolMax, true);
   ST_Report("S14", ST_Near(n1, 0.29, 1e-9) && ST_Near(n2, 0.30, 1e-9) && ST_Near(n3, 5.00, 1e-9),
             DoubleToString(n1, 2) + " / " + DoubleToString(n2, 2) + " / " + DoubleToString(n3, 2) + " (期望 0.29 / 0.30 / 5.00)", passed, total);

   bool allOK = (passed == total);
   Log_Emit(allOK ? "INFO" : "ERROR", "SELFTEST", (allOK ? "SELFTEST PASS (" : "SELFTEST FAIL (") + IntegerToString(passed) + "/" + IntegerToString(total) + ")");
   return allOK;
}

//+------------------------------------------------------------------+
//| OnInit 辅助                                                      |
//+------------------------------------------------------------------+
bool Init_Fail(const string what)
{
   Log_Write(LOG_ERROR, "INIT", "参数错误: " + what);
   return false;
}

// 第 4.1 节参数校验（外加防止崩溃/越界的防御性检查）
bool Init_ValidateInputs()
{
   if(InpTimeframe != PERIOD_M15 && InpTimeframe != PERIOD_H1 && InpTimeframe != PERIOD_H4)
      return Init_Fail("InpTimeframe 只能是 PERIOD_M15 / PERIOD_H1 / PERIOD_H4");
   if(!(InpEntryRetracePct > 0.0 && InpEntryRetracePct < InpStopRetracePct && InpStopRetracePct < 100.0))
      return Init_Fail("要求 0 < InpEntryRetracePct < InpStopRetracePct < 100");
   if(!(InpEntryRetracePct <= InpLateEntryMaxPct && InpLateEntryMaxPct < InpStopRetracePct))
      return Init_Fail("要求 InpEntryRetracePct <= InpLateEntryMaxPct < InpStopRetracePct");
   if(InpPipSize <= 0.0)      return Init_Fail("InpPipSize 必须 > 0");
   if(InpAddStepPips <= 0.0)  return Init_Fail("InpAddStepPips 必须 > 0");
   if(InpSessionStartHour < 0 || InpSessionStartHour > 23) return Init_Fail("InpSessionStartHour 范围 0~23");
   if(InpSessionEndHour < 1 || InpSessionEndHour > 24)     return Init_Fail("InpSessionEndHour 范围 1~24");
   if(InpNoEntryFridayHour < 0 || InpNoEntryFridayHour > 24) return Init_Fail("InpNoEntryFridayHour 范围 0~24");
   if(InpWeekendCloseHour < 0 || InpWeekendCloseHour > 23)   return Init_Fail("InpWeekendCloseHour 范围 0~23");
   if(InpTPMode == TP_FIXED_PIPS && InpTPFixedPips <= 0.0)   return Init_Fail("TP_FIXED_PIPS 需要 InpTPFixedPips > 0");
   if(InpTPMode == TP_R_MULTIPLE && InpTPRMultiple <= 0.0)   return Init_Fail("TP_R_MULTIPLE 需要 InpTPRMultiple > 0");
   if(InpTPMode == TP_TRAILING && (InpTrailStartPips <= 0.0 || InpTrailDistPips <= 0.0))
      return Init_Fail("TP_TRAILING 需要 InpTrailStartPips > 0 且 InpTrailDistPips > 0");
   if(InpMaxLot < SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN)) return Init_Fail("InpMaxLot 小于品种最小手数 SYMBOL_VOLUME_MIN");
   if(!Guard_ParseNewsWindows(InpNewsWindows, g_newsFrom, g_newsTo))
      return Init_Fail("InpNewsWindows 无法解析，格式: \"yyyy.mm.dd HH:MM-HH:MM;...\"");
   // --- 防御性检查（文档范围表中会导致越界/除零/逻辑反转的取值）
   if(InpMagic < 1 || InpMagic > 2147483647) return Init_Fail("InpMagic 范围 1~2147483647");
   if(InpFractalBars < 1)     return Init_Fail("InpFractalBars 必须 >= 1");
   if(InpLookbackBars < 20)   return Init_Fail("InpLookbackBars 必须 >= 20");
   if(InpMaxLegBars < 1)      return Init_Fail("InpMaxLegBars 必须 >= 1");
   if(InpATRPeriod < 1 || InpADXPeriod < 1) return Init_Fail("InpATRPeriod / InpADXPeriod 必须 >= 1");
   if(InpZigZagATRMult <= 0.0) return Init_Fail("InpZigZagATRMult 必须 > 0");
   if(InpWaveMaxAgeBars < 1)  return Init_Fail("InpWaveMaxAgeBars 必须 >= 1");
   if(InpStopBufferPips < 0.0 || InpMinAddToStopPips < 0.0 || InpMinSLDistancePips < 0.0)
      return Init_Fail("InpStopBufferPips / InpMinAddToStopPips / InpMinSLDistancePips 不能为负");
   if(InpFixedLot < 0.0 || InpMaxWaveRiskPct < 0.0 || InpMinMarginLevelPct < 0.0 || InpMaxDailyLossPct < 0.0)
      return Init_Fail("InpFixedLot / InpMaxWaveRiskPct / InpMinMarginLevelPct / InpMaxDailyLossPct 不能为负");
   if(InpMaxAdds < 0 || InpMaxOpenPositions < 1) return Init_Fail("InpMaxAdds 必须 >= 0，InpMaxOpenPositions 必须 >= 1");
   if(InpMaxSpreadPoints < 0 || InpSlippagePoints < 0 || InpMaxOrderRetries < 0)
      return Init_Fail("InpMaxSpreadPoints / InpSlippagePoints / InpMaxOrderRetries 不能为负");
   return true;
}

// OnInit 开头重置全部全局状态（换周期/改参数时 EA 不会被卸载，全局变量会保留旧值）
void Init_ResetGlobals()
{
   g_state = ST_SCAN;
   ZeroMemory(g_wave);
   g_boundaryUp = 0;
   g_boundaryDown = 0;
   g_lastBarTime = 0;
   g_closing = false;
   g_haltedToday = false;
   g_dayKey = 0;
   g_dayStartEquity = 0.0;
   g_hATR = INVALID_HANDLE;
   g_hADX = INVALID_HANDLE;
   g_pip = InpPipSize;
   g_tickValuePerUsdPerLot = 0.0;
   g_nextWaveId = 1;
   g_safeMode = false;
   g_readOnly = false;
   g_initOK = false;
   g_isHedging = false;
   g_isTester = (MQLInfoInteger(MQL_TESTER) != 0);
   g_drawEnabled = false;
   g_panelEnabled = false;
   g_fileLogEnabled = false;
   g_volStep = 0.01;
   g_volMin = 0.01;
   g_volMax = 100.0;
   g_tickValid = false;
   g_lastFillPrice = 0.0;
   g_lastEndReason = END_NONE;
   g_closeReason = END_NONE;
   g_closeMsg = "";
   g_nextCloseRetry = 0;
   g_nextOpenAttempt = 0;
   g_nextScanRetry = 0;
   g_lastExtLogBar = 0;
   g_lastExtFlush = 0;
   g_lastPanelTime = 0;
   g_lastTPSync = 0;
   g_scanDataOK = true;
   g_waveDirty = false;
   g_lastPosCount = 0;
   g_lastAvg = 0.0;
   g_lastVol = 0.0;
   g_lastGroupTP = 0.0;
   ArrayResize(g_thrKeys, 0);
   ArrayResize(g_thrTimes, 0);
   ArrayResize(g_newsFrom, 0);
   ArrayResize(g_newsTo, 0);
   g_logFileName = "TP37_" + _Symbol + "_" + IntegerToString(InpMagic) + ".log";
}

//+------------------------------------------------------------------+
//| OnInit（第 8.1 节）                                              |
//+------------------------------------------------------------------+
int OnInit()
{
   Init_ResetGlobals();
   bool isOptimization = (MQLInfoInteger(MQL_OPTIMIZATION) != 0);
   bool isVisual = (MQLInfoInteger(MQL_VISUAL_MODE) != 0);
   // 优化模式不写日志文件、不画图；非可视化回测没有图表，同样不画（提速）
   g_fileLogEnabled = (InpLogToFile && !isOptimization);
   g_drawEnabled    = (InpDrawChart && !isOptimization && !(g_isTester && !isVisual));
   g_panelEnabled   = (InpShowPanel && !isOptimization && !(g_isTester && !isVisual));

   // 1. 参数校验
   if(!Init_ValidateInputs()) return INIT_PARAMETERS_INCORRECT;
   if(StringLen(InpOrderComment) > 20) Log_Warn("INIT", "InpOrderComment 超过 20 字符，订单备注可能被服务器截断");

   // 2. 环境检查
   string symU = _Symbol;
   StringToUpper(symU);
   if(StringFind(symU, "XAU") < 0 && StringFind(symU, "GOLD") < 0)
      Log_Warn("INIT", "品种 " + _Symbol + " 不是黄金；InpPipSize 默认值按 XAUUSD 设定，请自行确认 pip 大小");
   g_isHedging = ((ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE) == ACCOUNT_MARGIN_MODE_RETAIL_HEDGING);
   if((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL && !InpAllowRealAccount)
   {
      // 底线 R4：真实账户默认拒绝运行
      Log_Write(LOG_ERROR, "INIT", "真实账户未获 Enoch 同意(InpAllowRealAccount=false)，EA 拒绝启动");
      return INIT_FAILED;
   }
   if(g_isTester) GlobalVariablesDeleteAll("TP37_");               // 每次回测从干净状态开始

   // 3. 常量
   g_pip = InpPipSize;
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickSize > 0.0) g_tickValuePerUsdPerLot = tickValue / tickSize;
   if(g_tickValuePerUsdPerLot <= 0.0)
   {
      Log_Write(LOG_ERROR, "INIT", "无法取得点值 tickValue=" + Util_D(tickValue, 5) + " tickSize=" + Util_D(tickSize, 5));
      return INIT_FAILED;
   }
   g_volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   g_volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   g_volMax  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   if(g_volStep <= 0.0 || g_volMin <= 0.0 || g_volMax <= 0.0)
   {
      Log_Write(LOG_ERROR, "INIT", "品种手数规格无效");
      return INIT_FAILED;
   }

   // 4. 指标句柄（ADX 缓冲区：0=ADX 主线, 1=+DI, 2=-DI）
   g_hATR = iATR(_Symbol, InpTimeframe, InpATRPeriod);
   g_hADX = iADX(_Symbol, InpTimeframe, InpADXPeriod);
   if(g_hATR == INVALID_HANDLE || g_hADX == INVALID_HANDLE)
   {
      Log_Write(LOG_ERROR, "INIT", "指标句柄创建失败 err=" + Util_I(GetLastError()));
      return INIT_FAILED;
   }

   // 5. 历史数据：不足则触发下载；仍不足只 WARN（扫描时会"历史不足"直到够）
   int bars = iBars(_Symbol, InpTimeframe);
   if(bars < InpLookbackBars + 50)
   {
      MqlRates warm[];
      CopyRates(_Symbol, InpTimeframe, 0, InpLookbackBars + 50, warm);
      bars = iBars(_Symbol, InpTimeframe);
      if(bars < InpLookbackBars + 50)
         Log_Warn("INIT", "历史K线不足: " + Util_I(bars) + " < " + Util_I(InpLookbackBars + 50) + "，数据够之前不会识别波段");
   }

   // 6. 交易对象配置
   g_trade.SetExpertMagicNumber((ulong)InpMagic);
   g_trade.SetDeviationInPoints((ulong)InpSlippagePoints);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetAsyncMode(false);
   g_trade.SetMarginMode();

   // 7. 自测
   if(InpRunSelfTest)
   {
      if(!SelfTest_All())
      {
         Log_Write(LOG_ERROR, "INIT", "自测未通过，EA 拒绝启动");
         return INIT_FAILED;
      }
   }

   // 8. 状态恢复
   Util_RefreshTick();
   ulong initTickets[];
   int positions = Pos_Collect(initTickets);
   if(positions > 0)
   {
      Store_RecoverFromPositions();                                // 第 9.3 节
   }
   else if(Store_LoadAll())
   {
      int savedTf = (int)Store_Get("tf", (double)(int)InpTimeframe);
      if(g_wave.valid && g_wave.entered)
      {
         // 停机期间持仓已被平：按历史成交判断原因并结束波段（更新 boundary，避免同一波段重复入场）
         Log_Write(LOG_INFO, "RECOVER", "停机期间持仓已平 id=" + Util_I((long)g_wave.id));
         Exit_OnPositionsGone();
      }
      else if(g_wave.valid)
      {
         if(savedTf != (int)InpTimeframe)
         {
            Log_Write(LOG_INFO, "RECOVER", "InpTimeframe 已改变，丢弃未入场的波段 id=" + Util_I((long)g_wave.id) + " 并重新扫描");
            Draw_Clear(false);
            g_wave.valid = false;
            g_state = ST_SCAN;
         }
         else
         {
            g_state = ST_WAVE_WAITING;
            Log_Write(LOG_INFO, "RECOVER", "从 GV 恢复未入场波段 id=" + Util_I((long)g_wave.id) + " dir=" + Util_DirName(g_wave.dir) +
                      " entryLevel=" + Util_P(g_wave.entryLevel) + " stopLevel=" + Util_P(g_wave.stopLevel));
            if(g_tickValid)
            {
               ENUM_WAVE_END_REASON r0 = END_NONE;
               string m0 = "";
               if(Wave_CheckInvalidation(g_wave, r0, m0)) Wave_End(r0, m0);
            }
         }
      }
      else g_state = ST_SCAN;
   }
   int dayKeyBefore = g_dayKey;
   Guard_DailyCheck();                                             // 初始化日界线
   if(dayKeyBefore != g_dayKey && !g_isTester)
      Log_Write(LOG_INFO, "INIT", "日初净值取当前净值 " + Util_D(g_dayStartEquity, 2) + "（若今天已交易过，重启后的日初净值是近似值）");

   // 9. 启动即扫描（不等下一根 K 线）；数据未就绪则在后续 tick 重试
   if(g_state == ST_SCAN && !g_readOnly)
   {
      SWave cand0;
      ZeroMemory(cand0);
      string why0 = "";
      if(Scan_FindStrongWave(cand0, why0)) Wave_Lock(cand0);
      else Log_Write(LOG_DEBUG, "SCAN_REJECT", why0);
      if(g_scanDataOK) g_lastBarTime = iTime(_Symbol, InpTimeframe, 0);
   }

   // 10. 画图与 INIT 日志
   if(g_wave.valid) Draw_Wave(g_wave);
   Log_Write(LOG_INFO, "INIT", "symbol=" + _Symbol + " tf=" + EnumToString(InpTimeframe) + " magic=" + Util_I(InpMagic) +
             " account=" + (g_isHedging ? "Hedging" : "Netting") + " tester=" + (g_isTester ? "yes" : "no") +
             " usdPerLotPerDollar=" + Util_D(g_tickValuePerUsdPerLot, 2) + " pip=" + Util_D(g_pip, 5) +
             " volMin=" + Util_D(g_volMin, 2) + " volMax=" + Util_D(g_volMax, 2) + " volStep=" + Util_D(g_volStep, 2) +
             " | dirMode=" + EnumToString(InpDirectionMode) + " swing=" + EnumToString(InpSwingMode) + " fractal=" + Util_I(InpFractalBars) +
             " lookback=" + Util_I(InpLookbackBars) + " K=" + Util_D(InpMinRangeATR, 2) + " minADX=" + Util_D(InpMinADX, 1) +
             " | entry%=" + Util_D(InpEntryRetracePct, 1) + " stop%=" + Util_D(InpStopRetracePct, 1) + " late%=" + Util_D(InpLateEntryMaxPct, 1) +
             " addStepPips=" + Util_D(InpAddStepPips, 1) + " maxAdds=" + Util_I(InpMaxAdds) +
             " | LPE=" + Util_I((int)InpLotPerEquity) + " fixedLot=" + Util_D(InpFixedLot, 2) + " maxLot=" + Util_D(InpMaxLot, 2) +
             " maxWaveRisk%=" + Util_D(InpMaxWaveRiskPct, 1) + " tpMode=" + EnumToString(InpTPMode) +
             " maxDailyLoss%=" + Util_D(InpMaxDailyLossPct, 1) + " maxOpen=" + Util_I(InpMaxOpenPositions) +
             " | state=" + EnumToString(g_state) + " newsWindows=" + Util_I(ArraySize(g_newsFrom)));
   g_initOK = true;
   Draw_Panel();
   // 11.（不使用定时器，只用 OnTick）
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| OnTick（第 8.2 节）                                              |
//+------------------------------------------------------------------+
// 面板节流：每秒最多刷新一次
void Tick_Panel()
{
   if(!g_panelEnabled && !g_drawEnabled) return;
   datetime now = TimeCurrent();
   if(now == g_lastPanelTime) return;
   g_lastPanelTime = now;
   Draw_Panel();
   if(g_drawEnabled) ChartRedraw(0);
}

void OnTick()
{
   if(!g_initOK) return;
   if(!Util_RefreshTick()) return;
   if(!Util_EnvOK() || g_readOnly)                                 // 连接/自动交易不可用或只读：不做任何交易逻辑，但仍更新面板
   {
      Tick_Panel();
      return;
   }
   Guard_DailyCheck();
   if(Guard_WeekendCheck())                                        // 周末平仓
   {
      Tick_Panel();
      return;
   }
   datetime barTime = iTime(_Symbol, InpTimeframe, 0);
   bool newBar = (barTime != g_lastBarTime);
   if(newBar) g_lastBarTime = barTime;
   if(!g_wave.valid && g_state != ST_SCAN) g_state = ST_SCAN;      // 防御

   // --- ST_SCAN：只在新 K 线扫描（数据未就绪时每 5 秒重试一次）
   if(g_state == ST_SCAN)
   {
      bool retry = (!g_scanDataOK && TimeCurrent() >= g_nextScanRetry);
      if(newBar || retry)
      {
         SWave cand;
         ZeroMemory(cand);
         string why = "";
         if(Scan_FindStrongWave(cand, why))
         {
            Wave_Lock(cand);                                       // → ST_WAVE_WAITING，并立刻落入下面的等待逻辑
         }
         else
         {
            if(!g_scanDataOK) g_nextScanRetry = (datetime)(TimeCurrent() + 5);
            Log_Throttled(LOG_DEBUG, "SCAN_REJECT", why, PeriodSeconds(InpTimeframe) - 1);
         }
      }
   }

   // --- ST_WAVE_WAITING：终点更新 → 作废判断 → 入场
   if(g_state == ST_WAVE_WAITING)
   {
      string extMsg = "";
      if(Wave_ExtendEnd(g_wave, g_tick.bid, extMsg))
      {
         g_waveDirty = true;
         if(g_lastExtLogBar != barTime)                            // WAVE_EXTENDED 每根 K 线最多一条
         {
            g_lastExtLogBar = barTime;
            Log_Write(LOG_INFO, "WAVE_EXTENDED", extMsg);
         }
      }
      // 终点延伸后的持久化/重画做节流（新 K 线或每 10 秒一次），不是每个 tick 写 GV
      if(g_waveDirty && (newBar || (long)(TimeCurrent() - g_lastExtFlush) >= 10))
      {
         g_waveDirty = false;
         g_lastExtFlush = TimeCurrent();
         Store_SaveAll();
         Draw_Wave(g_wave);
      }
      ENUM_WAVE_END_REASON r = END_NONE;
      string m = "";
      if(Wave_CheckInvalidation(g_wave, r, m)) Wave_End(r, m);
      else Entry_TryOpenFirst();
   }
   // --- ST_IN_POSITION：出场优先于加仓
   else if(g_state == ST_IN_POSITION)
   {
      if(g_closing)
      {
         if(TimeCurrent() >= g_nextCloseRetry) Exit_CloseAll(g_closeReason, g_closeMsg);   // 重试残留平仓
      }
      else
      {
         Exit_Manage();
         if(g_state == ST_IN_POSITION && !g_closing) Add_Manage();
      }
   }
   Tick_Panel();
}

//+------------------------------------------------------------------+
//| OnDeinit（第 8.3 节）                                            |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(g_initOK) Store_SaveAll();                                   // 初始化失败时不覆盖已存状态
   if(g_hATR != INVALID_HANDLE) IndicatorRelease(g_hATR);
   if(g_hADX != INVALID_HANDLE) IndicatorRelease(g_hADX);
   // 不平仓：EA 被移除或终端关闭时，持仓靠服务器端 SL/TP 保护
   if(reason == REASON_REMOVE || reason == REASON_CHARTCLOSE || reason == REASON_PROGRAM) Draw_Clear(true);
   Comment("");
   Log_Write(LOG_INFO, "DEINIT", "reason=" + Util_I(reason));
   g_initOK = false;
}
//+------------------------------------------------------------------+
