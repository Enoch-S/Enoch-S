//+------------------------------------------------------------------+
//|                                              TrendPullback37.mq5 |
//|  黄金（XAUUSD）趋势回调 EA —— 按 ARCHITECTURE.md v1.2 实现        |
//|  趋势判定默认 STRAT_07B（四指标全过）；默认变体 B（只在 37% 挂一单）|
//|  ⚠ 07b 与 07 的回测都没有通过（FAIL）。本 EA 只用于 Strategy       |
//|    Tester 与模拟盘验证，不构成投资建议，不批准实盘。               |
//|    默认参数下成交很少，这是正确现象，不是 bug。                    |
//|  卸载提醒：EA 被移除时不会自动平仓（持仓依靠服务器端 SL/TP）。     |
//|    周五平仓必须在 EA 仍运行时于纽约 15:30 前完成。                 |
//+------------------------------------------------------------------+
#property copyright "TrendPullback37"
#property version   "1.20"
#property description "Trend pullback 37% entry, optional equal-size adds, 45% hard group stop. XAUUSD."

#include <Trade\Trade.mqh>
#include <Trade\OrderInfo.mqh>
#include <Trade\PositionInfo.mqh>

enum ENUM_STRAT_MODE     { STRAT_07 = 0, STRAT_07B = 1 };
enum ENUM_SL_VARIANT     { SL_FIXED_PCT = 0, SL_ATR = 1 };
enum ENUM_SWING_MODE     { SWING_NBAR = 0, SWING_FRACTAL = 1, SWING_ZIGZAG = 2 };
enum ENUM_TRADE_DIR      { DIR_BOTH = 0, DIR_LONG_ONLY = 1, DIR_SHORT_ONLY = 2 };
enum ENUM_DST_MODE       { DST_NONE = 0, DST_US = 1, DST_EU = 2 };
enum ENUM_ENTRY_MODE     { ENTRY_LIMIT = 0, ENTRY_MARKET = 1 };
enum ENUM_LOT_MODE       { LOT_RISK_PCT = 0, LOT_EQUITY_STEP = 1 };
enum ENUM_LOT_PER_EQUITY { LPE_100 = 100, LPE_200 = 200, LPE_300 = 300, LPE_400 = 400, LPE_1000 = 1000 };
enum ENUM_TP_MODE        { TP_NONE = 0, TP_FIXED_PIPS = 1, TP_R_MULTIPLE = 2, TP_SWING_EXTREME = 3,
                           TP_FIB = 4, TP_TRAILING = 5 };
enum ENUM_NEWS_MODE      { NEWS_OFF = 0, NEWS_CSV = 1, NEWS_CSV_CALENDAR = 2 };
enum ENUM_NEWS_POS       { NEWS_HOLD = 0, NEWS_FLATTEN = 1, NEWS_BE = 2 };
enum ENUM_LOG_LEVEL      { LOG_ERROR = 0, LOG_INFO = 1, LOG_DEBUG = 2 };
enum ENUM_EA_STATE       { ST_SCAN = 0, ST_ARMED = 1, ST_IN_POSITION = 2 };
enum ENUM_WAVE_END_REASON{ END_NONE = 0, END_STOPPED = 1, END_TAKE_PROFIT = 2, END_TRAIL = 3,
                           END_GAP_PAST_STOP = 4, END_LATE = 5, END_EXPIRED = 6,
                           END_DAILY_LOSS = 7, END_WEEKLY_LOSS = 8, END_DRAWDOWN_KILL = 9,
                           END_WEEKEND = 10, END_NEWS_FLAT = 11, END_RISK_SKIP = 12,
                           END_D_TOO_SMALL = 13, END_NEW_EXTREME = 14, END_DATA_GAP = 15,
                           END_SYNC_FAIL = 16, END_TIMEOUT = 17, END_MANUAL = 18,
                           END_HALT = 19, END_GATE_RECHECK = 20, END_SL_TOO_FAR = 21 };

//--- 硬上限（#define，第 2 节）：不是 input，任何输入都不能覆盖
#define TP37_HARD_MAX_WAVE_RISK_PCT   1.0
#define TP37_HARD_MAX_ADDS            3
#define TP37_HARD_MAX_OPEN_POSITIONS  4
#define TP37_HARD_MIN_ADD_STEP_USD    2.0
#define TP37_HARD_MAX_DAILY_LOSS_PCT  2.0
#define TP37_HARD_MAX_WEEKLY_LOSS_PCT 4.0
#define TP37_HARD_MAX_DD_KILL_PCT     8.0
#define TP37_HARD_MIN_SLIP_USD        0.50
#define TP37_HARD_MAX_SL_RET_PCT      78.6    // 任何止损变体都不得比此回调百分比更深
#define TP37_HARD_MIN_D_REAL_USD      12.0    // 真实账户的最小 D 下限（模拟/测试器可低至输入下限 5，会 WARN）
#define TP37_WARMUP_BARS_07B          300     // 07b 指标预热根数，预热期不产生信号
#define TP37_GV_PREFIX                "TP37_"
#define TP37_LOCK_TTL_SEC             30
//--- 实现用辅助常量（不改变策略语义）
#define TP37_USED_MAX                 32      // 已用高点/已耗尽低点最多保留个数
#define TP37_IND_TRIM_AT              8192    // 指标数组超过该长度时丢弃前端（不重新播种）
#define TP37_IND_KEEP                 4096    // 丢弃后保留的根数
#define TP37_MAX_LEVELS               4       // 价位数上限（= 硬上限 3 次加仓 + 第一单）
#define TP37_EPS                      1e-12   // 阈值比较容差（第 10.7 节）

//--- inputs（由参数表生成，与第 4 节 / 第 6.1 节完全一致，共 117 个）
input group "1 基础与安全"
input long InpMagic = 20260707;
input string InpOrderComment = "TP37";
input ENUM_TIMEFRAMES InpTimeframe = PERIOD_H1;
input ENUM_TRADE_DIR InpDirMode = DIR_BOTH;
input bool InpAllowRealAccount = false;
input bool InpAllowNetting = false;
input bool InpRunSelfTest = false;
input bool InpResetHaltSwitch = false;

input group "2 时区与夏令时"
input int InpBrokerGMTOffsetWinter = 2;
input ENUM_DST_MODE InpBrokerDSTMode = DST_US;

input group "3 波段识别与趋势判定"
input ENUM_STRAT_MODE InpStratMode = STRAT_07B;
input ENUM_SWING_MODE InpSwingMode = SWING_NBAR;
input int InpSwingLookbackN = 0;
input int InpFractalBars = 3;
input double InpZigZagATRMult = 1.5;
input int InpLookbackBars = 0;
input int InpATRPeriod = 14;
input int InpADXPeriod = 14;
input int InpMinBars = 5;
input double InpGateADXMin = 25.0;
input double InpGateMinMult = 3.0;
input double InpGateERMin = 0.40;
input double InpGateSlopeMin = 0.08;
input int InpMaPeriod = 50;
input int InpMaSlopeBars = 10;
input int InpGateAt = 0;
input int InpGateRecheck = 0;
input int InpGateERWin = 0;
input double Inp07MinRangeATR = 6.0;
input double Inp07MinER = 0.40;
input double Inp07MinSlope = 0.15;
input double Inp07ADXMin = 0.0;
input double InpPbStartATR = 0.5;
input int InpMaxWaitBars = 0;
input int InpMaxPerL = 1;
input double InpGapMaxATR = 3.0;

input group "4 入场、加仓与止损价"
input ENUM_ENTRY_MODE InpEntryMode = ENTRY_LIMIT;
input double InpEntryRetracePct = 37.0;
input double InpStopRetracePct = 45.0;
input ENUM_SL_VARIANT InpSlVariant = SL_FIXED_PCT;
input double InpSlDistATR = 1.5;
input double InpSlMaxRetPct = 78.6;
input double InpLateEntryMaxPct = 38.0;
input double InpStopBufferUSD = 0.0;
input double InpPipSize = 0.10;
input bool InpAddOnEnabled = false;
input double InpAddStepUSD = 5.00;
input int InpMaxAdds = 2;
input double InpMinAddToStopUSD = 1.00;
input double InpMinD_USD = 12.0;
input double InpCostMinStopPct = 0.0;
input double InpCostMaxCostToD = 0.10;

input group "5 手数与风险预算"
input ENUM_LOT_MODE InpLotMode = LOT_EQUITY_STEP;
input ENUM_LOT_PER_EQUITY InpLotPerEquity = LPE_1000;
input double InpFixedLot = 0.0;
input double InpMaxLot = 2.0;
input double InpMaxWaveRiskPct = 0.5;
input int InpCapPriority = 0;
input double InpRiskSpreadUSD = 0.60;
input double InpRiskSlipUSD = 0.50;
input double InpRiskGapBufATR = 0.25;
input double InpRiskCommUSD = 0.0;
input double InpStressGapATR = 1.9;
input double InpStressMaxPct = 2.0;
input double InpMinMarginLevelPct = 300.0;
input bool InpTesterDisableRiskCap = false;

input group "6 止盈"
input ENUM_TP_MODE InpTPMode = TP_SWING_EXTREME;
input double InpTPFixedPips = 200.0;
input double InpTPRMultiple = 1.5;
input double InpTPFib = 1.272;
input double InpTPBufUSD = 0.0;
input double InpTrailStartR = 1.0;
input double InpTrailATRMult = 2.0;
input bool InpUseServerTP = true;
input double InpBeTriggerR = 0.0;
input int InpMaxHoldBars = 0;

input group "7 保护与熔断"
input double InpMaxSpreadUSD = 0.50;
input double InpSlippageUSD = 0.30;
input int InpMaxOrderRetries = 3;
input double InpMaxDailyLossPct = 1.0;
input double InpMaxWeeklyLossPct = 2.0;
input double InpDrawdownPausePct = 5.0;
input double InpDrawdownKillPct = 8.0;
input int InpMaxConsecLosses = 3;
input int InpMaxWavesPerDay = 2;
input int InpMaxOpenPositions = 3;
input bool InpUseNewsFilter = true;
input ENUM_NEWS_MODE InpNewsMode = NEWS_CSV;
input string InpNewsFile = "xau_news.csv";
input int InpNewsNFPBeforeMin = 30;
input int InpNewsNFPAfterMin = 30;
input int InpNewsCPIBeforeMin = 30;
input int InpNewsCPIAfterMin = 30;
input int InpNewsFOMCBeforeMin = 30;
input int InpNewsFOMCAfterMin = 60;
input int InpNewsOtherBeforeMin = 10;
input int InpNewsOtherAfterMin = 10;
input ENUM_NEWS_POS InpNewsPosAction = NEWS_FLATTEN;
input int InpNewsFlattenLeadMin = 15;
input bool InpNewsFailSafe = true;
input string InpNewsManualWindows = "";
input bool InpManualPause = false;
input int InpFridayNoEntryNY = 1300;
input int InpFridayFlatNY = 1530;
input bool InpCloseBeforeWeekend = true;
input int InpWeekOpenBlockMin = 60;
input int InpRolloverStartNY = 1645;
input int InpRolloverEndNY = 1815;
input string InpBlockDates = "12.24,12.25,12.31,01.01";

input group "8 状态、日志与图表"
input ENUM_LOG_LEVEL InpLogLevel = LOG_INFO;
input bool InpLogToFile = true;
input bool InpStateUseGV = true;
input bool InpDrawChart = true;
input bool InpShowPanel = true;
input color InpColorSwing = clrDodgerBlue;
input color InpColorEntry = clrLimeGreen;
input color InpColorStop = clrRed;

//+------------------------------------------------------------------+
//| 结构体（第 6.2 / 8.2 节）                                        |
//+------------------------------------------------------------------+
struct SPivot { datetime time; double price; int shift; };

//--- 指标（第 3.3 节；自写，不用指标句柄）。两套坐标：g_ind[0]=多头，g_ind[1]=空头（取负）
struct SInd
{
   int      n;                              // 已喂入根数；最新一根序号 k = n−1
   datetime t[];                            // 每根开盘时间
   double   h[], l[], c[];                  // 本坐标系下的 h', l', c'
   double   tr[], atr[], pdi[], mdi[], adx[], ema[], slope[];   // 无值处填 EMPTY_VALUE
   double   sTR, sPDM, sMDM;                // Wilder 平滑和（当前值）
   double   dxSum;                          // 累加 DX[p..2p−2]，k=2p−1 时得到 ADX 首值
   bool     mirror;                         // true=空头（喂入时取负并交换高低）
   // 以下两项为实现辅助（文档未列）：
   double   o[];                            // 本坐标系下的开盘价 o'（仅数据缺口守卫 InpGapMaxATR 使用）
   int      base;                           // 已从数组前端丢弃的根数；绝对序号 = base + k（预热按绝对序号判断）
};

//--- 趋势判定结果（g 时刻的值，冻结进 SWave）
struct SGate
{
   bool   pass;
   string failWhy;                          // "ADX" / "DI" / "MULT" / "ER" / "SLOPE" / "NB" / "WARMUP"
   int    g;                                // 判定时点序号
   double adx, pdi, mdi, mult, er, slope, atrEi;
};

struct SWave
{
   bool      valid;
   ulong     id;
   int       dir;                 // +1 / -1
   double    L, H, A;             // 冻结的几何（布防后不得改）
   datetime  startTime, endTime;  // Li / Ei 时间
   int       liShiftAtArm, eiShiftAtArm; // 仅日志
   int       nb;
   double    atrAtArm;            // ATR14[bar1]（布防时），风险预算用
   double    atrAtEi;             // ATR14[Ei]（07b 倍数用）
   // 趋势判定在 g 时刻的值，布防时冻结，之后不再改（第 3.3.4 节）
   int       gateG;               // 判定时点序号 g（InpGateAt=0 时 = Ei）
   double    adxG, pdiG, mdiG;    // ADX、+DI、−DI（多头坐标；空头为取负后的值）
   double    slopeG;              // EMA 斜率（ATR/根）
   double    erG;                 // ER
   double    multEi;              // A / ATR14[Ei]
   double    strengthATR;         // 同 multEi，用于多空同时合格时取大者
   double    er07, slope07;       // 仅 STRAT_07 模式：ER 与叶子斜率
   double    E1, S, D, step;      // 冻结
   datetime  armedTime;
   int       nPlanned;            // 计划加仓次数（不含第一单）
   int       nMaxOrders;          // = nPlanned+1
   double    lot;                 // 锁定手数
   bool      entered;
   double    entry0Fill;          // 第一单实际成交价（0=尚未成交）
   double    budgetLoss, stressLoss;  // 布防时的预算/压力亏损（账户币种）
   int       filledCount;         // 已成交张数（按实际成交，部分成交也计 1 张但按实际手数记账）
   double    filledVolume;        // 已成交总手数
   int       skipMask;            // bit k 表示 E_k 已被永久跳过
   bool      trailActive; double trailSL;
   bool      safeMode;            // GV 丢失后的只管理持仓、不再加仓/重挂
   ulong     pendingTickets[4];   // 最多 4 张挂单
};

//--- 扫描/判定阈值快照（实现辅助）：OnInit 由 input 生成一次；自测可直接构造。
//    模式隔离：07B 模式不读取 Inp07*（r07* 置 0），07 模式不读取 InpGate*/InpMaPeriod/InpMaSlopeBars（置 0）
struct SScanCfg
{
   int    stratMode;              // STRAT_07B / STRAT_07
   int    swingMode;              // SWING_NBAR / SWING_FRACTAL / SWING_ZIGZAG
   int    N, minBars, warmup;     // 窗口、腿最少根数、预热根数（绝对序号）
   int    fractalBars;
   double zzMult;
   int    pAtr, pAdx, pMa, sb;    // 周期：ATR、ADX、EMA、斜率回看
   int    gateAt, erWin, recheck; // 07b
   double adxMin, multMin, erMin, slopeMin;                 // 07b
   double r07MinRange, r07MinER, r07MinSlope, r07ADXMin;    // 07
   double pbStartATR, entryPct, stopPct, stopBuf, lateMaxPct;
   int    slVariant, entryMode;
   double slDistATR, slMaxRet, gapMaxATR, addStep;
};

//--- 启动重放的虚拟状态机（实现辅助）：0=扫描 1=虚拟布防 2=虚拟持仓
struct SVirt
{
   int    state;
   SWave  w;
   int    armIdx;
   double tp;
   int    day, wavesToday, armedTotal;
};

//--- 价位（E_k）状态
enum ENUM_LV_STATE { LV_NONE = 0, LV_PENDING = 1, LV_FILLED = 2, LV_SKIPPED = 3 };

//+------------------------------------------------------------------+
//| 全局变量（第 6.2 节）                                            |
//+------------------------------------------------------------------+
ENUM_EA_STATE g_state;
SWave         g_wave;
datetime      g_usedEi[], g_usedLi[];  // 已用高点/已耗尽低点的时间戳
datetime      g_lastBarTime;
int           g_dayKey, g_weekKey;     // 纽约 17:00 对齐的日/周键
double        g_dayStartEquity, g_weekStartEquity, g_peakEquity;
bool          g_haltedToday, g_haltedWeek, g_ddPaused, g_killed;
int           g_consecLosses, g_wavesToday;
bool          g_closing;
CTrade        g_trade;
SInd          g_ind[2];                // 指标数组：0=多头坐标，1=空头坐标（取负）
double        g_pointPerUsd;           // 1 美元对应的价格单位（黄金=1）
int           g_contractDigits;        // 手数步长的小数位数（0.01 → 2）
datetime      g_lockHeartbeat;         // 最近一次刷新实例锁心跳的服务器时间（仅显示）

//--- 实现辅助全局变量
int           g_usedEiDir[], g_usedLiDir[], g_usedLiCnt[];   // 与 g_usedEi/g_usedLi 平行：方向、同一低点已做次数
SScanCfg      g_cfg;
bool          g_initOK, g_isTester, g_isOptim, g_isReal, g_useGV;
bool          g_indReady, g_inReplay, g_firstTickDone;
MqlTick       g_tick;
bool          g_tickValid;
double        g_tickSize, g_volStep, g_volMin, g_volMax, g_contract;
string        g_logFileName;
int           g_logHandle;
bool          g_fileLogEnabled;
string        g_thrKeys[];
datetime      g_thrTimes[];
string        g_onceKeys[];
int           g_oncePos;
bool          g_drawEnabled, g_panelEnabled;
datetime      g_lastPanelTime;
ulong         g_nextWaveId;
int           g_lvState[4];            // 每个价位 E_k 的状态（ENUM_LV_STATE）
double        g_lvVol[4], g_lvPrice[4];// 每个价位的实际成交手数与成交价
bool          g_pendPulled;            // 未成交挂单因过滤窗口被撤下（窗口结束后只重挂未跳过且未被穿过的价位）
double        g_groupSL, g_groupTP;    // 整组当前止损（=S，保本/移动止损后只收紧）与止盈
bool          g_recheckDone;           // 第一单成交后的预算复核（G4）是否已做
datetime      g_firstFillTime;
double        g_trailExtreme;          // 移动止损启动后的最高（多）/最低（空）价
ENUM_WAVE_END_REASON g_closeReason, g_lastEndReason;
string        g_closeMsg;
datetime      g_newsTime[];            // 新闻事件（UTC，升序）
int           g_newsType[];            // 0=NFP 1=CPI 2=FOMC 3=OTHER_HIGH
datetime      g_manFrom[], g_manTo[];  // 手动暂停窗（UTC）
bool          g_newsLoaded;
datetime      g_newsLastEvent;
int           g_blockDates[];          // MM*100+DD（纽约日历）
int           g_tzState;               // 1=自检通过 0=对不齐 -1=尚无法自检
bool          g_lockHeld, g_lockLost;
long          g_lockBeatMs;
double        g_peakSaved;
datetime      g_keyCheckTime, g_winCheckTime;
bool          g_winBlocked;
string        g_winWhy;
bool          g_guardBelowG13;         // 守卫低于风控 G13（仅测试器/模拟）
double        g_lastDMin;
string        g_lastDMinDetail;
double        g_lastLotsEq, g_lastLotsCap, g_lastLotsStress;
SWave         g_replayWave;            // 启动重放结束时仍有效、尚无成交的已布防波段（第一个 tick 实际挂出）
bool          g_replayPending;
datetime      g_replayBarTime;
datetime      g_minSlot;               // 每分钟重算一次的标志（周五平仓、重大数据临近）
bool          g_minFriFlat, g_minNewsLead;

//+------------------------------------------------------------------+
//| 前向声明（第 8 节规定的函数与实现辅助函数；签名与定义一致）      |
//+------------------------------------------------------------------+
string Log_LevelName(const ENUM_LOG_LEVEL lvl);
void Log_Emit(const string lvlName, const string tag, const string msg);
void Log_Write(const ENUM_LOG_LEVEL lvl, const string tag, const string msg);
void Log_Warn(const string tag, const string msg);
void Log_Throttled(const ENUM_LOG_LEVEL lvl, const string key, const string msg, const int seconds);
bool Log_Once(const string key);
string Util_P(const double price);
string Util_D(const double v, const int dg);
string Util_I(const long v);
string Util_T(const datetime t);
string Util_DirName(const int dir);
string Util_B(const bool b);
string Util_V(const double v, const int dg);
bool Util_RefreshTick();
double Util_SpreadUSD();
double Util_StopsDist();
double Util_FreezeDist();
double Util_NormPrice(const double price);
int Util_StepDigits(const double step);
string Util_Lot(const double lots);
bool Util_DirAllowed(const int dir);
bool Util_EnvOK();
bool Util_ParseUInt(const string s, int &value);
bool Util_ParseDate(const string s, datetime &dayStart);
bool Util_ParseHHMM(const string s, int &minutes);
bool Util_ParseDateTime(const string s, datetime &tOut);
bool Util_ValidHHMM(const int hhmm);
int Tz_SundayOfMonth(const int year, const int mon, const int nth);
datetime Tz_MakeUtc(const int year, const int mon, const int day, const int hour);
bool Tz_IsUsDst(const datetime utc);
bool Tz_IsEuDst(const datetime utc);
datetime Tz_ServerToUtcP(const datetime tsrv, const int winter, const int mode);
datetime Tz_ServerToUtc(const datetime tsrv);
datetime Tz_UtcToNewYork(const datetime utc);
void Tz_NewYorkParts(const datetime tsrv, MqlDateTime &ny);
int Tz_HHMM(const MqlDateTime &ny);
datetime Tz_TradeClock(const datetime tsrv);
int Tz_DayKey(const datetime tsrv);
int Tz_WeekKey(const datetime tsrv);
datetime Tz_DayStartSrv(const datetime tsrv);
datetime Tz_WeekStartSrv(const datetime tsrv);
bool Tz_InitSelfCheck();
string Store_Key(const string name);
void Store_Set(const string name, const double v);
double Store_Get(const string name, const double def);
void Store_SaveGuards();
void Store_SaveAll();
bool Store_LoadAll();
bool Lock_Acquire();
void Lock_Heartbeat();
void Lock_Release();
int Pos_Collect(ulong &tickets[]);
int Ord_Collect(ulong &tickets[]);
void Group_Stats(double &avg, double &volume, double &floating, int &count);
int Hist_CollectIds(long &ids[]);
void Hist_Summary(const datetime fromTime, double &pnl, double &lastOutPrice, ENUM_DEAL_REASON &lastReason, bool &foundOut);
double Hist_RealizedSince(const datetime fromTime);
bool Ord_FillInfo(const ulong orderTicket, const long positionId, double &vol, double &price);
int Ord_Probe(const ulong ticket, double &vol, double &price);
bool Trade_IsRetryable(const uint retcode);
bool Trade_PlaceLimit(const int dir, const double lots, const double price, const double sl, const double tp, const string comment, ulong &ticket);
bool Trade_BuyLimit(const double lots, const double price, const double sl, const double tp, const string comment, ulong &ticket);
bool Trade_SellLimit(const double lots, const double price, const double sl, const double tp, const string comment, ulong &ticket);
bool Trade_OpenMarket(const int dir, const double lots, const double sl, const double tp, const string comment, ulong &ticket, double &fillPrice, double &fillVol);
bool Trade_Close(const ulong ticket);
bool Trade_ModifySLTP(const ulong ticket, const double sl, const double tp);
bool Trade_ModifyOrder(const ulong ticket, const double sl, const double tp);
bool Trade_DeleteOrder(const ulong ticket);
void Ind_Reset(SInd &I, const bool mirror);
void Ind_Trim(SInd &I);
void Ind_FeedCore(SInd &I, const datetime t, const double rawO, const double rawH, const double rawL, const double rawC, const int pAtr, const int pAdx, const int pMa, const int sb);
void Ind_FeedBar(SInd &I, const datetime t, const double rawO, const double rawH, const double rawL, const double rawC);
void Ind_Feed(SInd &I, const datetime t, const double rawH, const double rawL, const double rawC);
double Ind_ERLeg(const SInd &I, const int li, const int ei);
double Ind_ERWin(const SInd &I, const int g, const int win);
void Gate_Clear(SGate &out);
bool Gate07B_Eval(const int nb, const double adx, const double pdi, const double mdi, const double mult, const double er, const double slope, const int minBars, const double adxMin, const double multMin, const double erMin, const double slopeMin, string &failWhy);
bool Gate07_Eval(const double A, const double atr1, const int nb, const double er, const int minBars, const double minRange, const double minER, const double minSlope, const double adxMin07, const double adx1, const double pdi1, const double mdi1, string &failWhy);
bool Gate07BCore(const SInd &I, const int li, const int ei, const int kb, const SScanCfg &cfg, SGate &out);
bool Gate07Core(const SInd &I, const int li, const int ei, const int kb, const SScanCfg &cfg, SGate &out);
bool Gate07B(const SInd &I, const int li, const int ei, const int kb, SGate &out);
bool Gate07(const SInd &I, const int li, const int ei, const int kb, SGate &out);
bool Gate_RecheckCancelPure(const int mode, const double pdi, const double mdi, const double adx, const double slope, const double adxMin, const bool hasFill);
bool Gate_RecheckCancel(const SInd &I, const int kb);
int Scan_EffNPure(const int mode, const ENUM_TIMEFRAMES tf, const int inpN);
int Scan_EffLookbackPure(const int mode, const ENUM_TIMEFRAMES tf, const int inpLookback, const int effN);
int Scan_EffMaxWaitPure(const int mode, const ENUM_TIMEFRAMES tf, const int inpWait, const int effN);
int Scan_EffN();
int Scan_EffLookback();
int Scan_EffMaxWait();
bool Val_Lookback07B(const int effLookback, const int effN);
void Scan_SetPivot(const SInd &I, const int kb, const int k, const bool isHigh, SPivot &pv);
bool Scan_HighAfter(const SInd &I, const int kb, const int li, int &ei);
int Scan_PivotsNBar(const SInd &I, const int kb, const int N, SPivot &lowPv, SPivot &highPv);
int Scan_PivotsFractal(const SInd &I, const int kb, const int N, const int fb, SPivot &lowPv, SPivot &highPv);
int Scan_PivotsZigZag(const SInd &I, const int kb, const int N, const double mult, SPivot &lowPv, SPivot &highPv);
bool Wave_GeomPure(const int dir, const double L, const double H, const double entryPct, const double stopPct, const int slVariant, const double slDistATR, const double slMaxRetPct, const double atr1, const double bufUSD, double &E1, double &S, double &D, double &depthPct);
double Wave_RetracePct(const int dir, const double L, const double H, const double price);
bool Wave_RecomputeCfg(SWave &w, const SScanCfg &cfg);
bool Wave_Recompute(SWave &w);
void Wave_Freeze(SWave &w);
int Wave_FindUsedEi(const datetime eiTime, const int dir);
bool Wave_HighUsed(const datetime eiTime, const int dir);
void Wave_MarkHighUsed(const datetime eiTime, const int dir);
void Wave_UnmarkHighUsed(const datetime eiTime, const int dir);
int Wave_FindUsedLi(const datetime liTime, const int dir);
bool Wave_LowExhausted(const datetime liTime, const int dir);
void Wave_MarkLowExhaustedEx(const datetime liTime, const int dir, const bool full);
void Wave_MarkLowExhausted(const datetime liTime, const int dir);
void Scan_CfgFromInputs(SScanCfg &cfg);
bool Scan_VolHealthy(const double atr, const double closePrice);
bool Scan_BuildCore(const SInd &I, const SScanCfg &cfg, const int dir, SWave &cand, SGate &gate, string &whyNot);
bool Scan_BuildFromClosedBars(const int dir, SWave &cand, string &whyNot);
bool Scan_IsLate(const SWave &w, const MqlRates &rates[]);
int Scan_EvaluateCore(const SInd &IL, const SInd &IS, const SScanCfg &cfg, const int dirMode, SWave &cand, string &why);
int Scan_Evaluate(SWave &cand, string &why);
double Size_Contract();
double Size_NormalizeDownPure(const double lots, const double volStep, const double volMin);
double Size_NormalizeDown(const double lots);
int Size_NMaxPure(const double D, const double minGap, const double step);
int Size_NMax(const SWave &w);
double Size_LossUnitPure(const int dir, const double E1, const double S, const double step, const int n, const double atr, const double e0Override, const bool stress, const double spreadUSD, const double slipUSD, const double gapBufATR, const double commUSD, const double stressGapATR);
double Size_LossUnit(const SWave &w, const int n, const double atr, const double e0Override, const bool stress);
double Cost_DMinPure(const double minD, const double spreadNow, const double slip, const double comm, const double maxCostToD, const double pct, const double close1, const double stopsUsd, double &estCost, double &dCost, double &dPct, double &dStops, string &which);
bool Cost_PassPure(const double D, const double dMin);
double Cost_DMin(string &detail);
bool Size_ComputePure(const int dir, const double E1, const double S, const double step, const double atr, const double eq, const int lotMode, const double lotPerEquity, const double fixedLot, const double maxLot, const double capMoney, const double stressMoney, const int nStart, const int capPriority, const double spreadUSD, const double slipUSD, const double gapBufATR, const double commUSD, const double stressGapATR, const double contract, const double volStep, const double volMin, const double volMax, int &nOut, double &lotOut, double &budget, double &stress, double &lotsEq, double &lotsCap, double &lotsStress, string &why);
bool Guard_MarginOK(const int dir, const double lots, const double price, const int count);
bool Size_Compute(SWave &w, int &nOut, double &lotOut, string &why);
void Size_RecheckAfterFill(SWave &w, const double actualE0);
int News_TypeFromString(const string s);
int News_BeforeSec(const int type);
int News_AfterSec(const int type);
bool News_ParseManual(const string text, datetime &from[], datetime &to[]);
bool News_Load();
bool News_FilterActive();
bool News_Reliable(const datetime utc);
int News_LowerBound(const datetime t);
bool News_InWindow(const datetime utc, string &why);
datetime News_ImminentEvent(const datetime utc, const int leadSec);
bool News_FlattenDue();
bool Guard_SpreadOK();
bool Guard_ParseBlockDates(const string text, int &dates[]);
bool Guard_SessionOKAt(const datetime tsrv, string &why);
bool Guard_SessionOK();
bool Guard_NewsOKAt(const datetime tsrv, string &why);
bool Guard_NewsOK();
bool Guard_WindowBlocked(string &why);
bool Guard_FridayFlatDue();
bool Guard_AllForArm(string &why);
void Guard_ReconstructDayStart();
void Guard_CircuitCheck();
double Wave_Level(const SWave &w, const int k);
string Wave_Comment(const SWave &w, const int k);
bool Exit_CalcTPPure(const int mode, const int dir, const double avg, const double S, const double L, const double H, const double fixedPips, const double pipSize, const double rMult, const double fib, const double buf, double &tp);
double Exit_CurrentTP();
void Lv_Reset();
void Lv_Skip(const int k, const string reason);
bool Lv_HasPending();
bool Lv_Crossed(const int k);
bool Arm_PlaceAllLimits(SWave &w);
bool Arm_CancelPendings(const string reason);
bool Arm_RehangUnskipped(SWave &w);
bool Arm_Commit(SWave &cand, string &why, const bool fromReplay);
bool Arm_Try();
void Fill_Record(const int k, const double vol, const double price, const bool final);
bool Fill_Process();
bool Mkt_Try();
bool Pend_Manage(const bool newBar);
void Add_Manage(const bool newBar);
bool Exit_SyncGroupTP();
bool Exit_EnsureStops();
bool Exit_CloseAll(const ENUM_WAVE_END_REASON r, const string msg);
void Exit_OnPositionsGone();
void Exit_Manage();
void Wave_End(const ENUM_WAVE_END_REASON r, const string msg);
int Ind_SyncToBar1();
bool Replay_Step(SVirt &v, const int i, const datetime barTime, const double hi, const double lo, const int ps, const int maxWait, const bool pure);
void Replay_Run(const MqlRates &rates[], const int got, const bool withSignals, const bool pure, const int ps, const int maxWait, SVirt &v, int &arms[]);
bool Scan_ReplayCore(const bool withSignals);
bool Gate_RecheckVirtual(const int dir);
void Scan_ReplayHistory();
void Replay_CommitPending(const bool newBar);
void Store_Recover(const bool hadState);
void Recover_RevalidateArmed();
string Draw_Prefix(const ulong id);
void Draw_Line(const string name, const datetime t1, const double p1, const datetime t2, const double p2, const color clr, const int width, const ENUM_LINE_STYLE style, const bool ray, const string text);
void Draw_Text(const string name, const datetime t, const double p, const string text, const color clr);
void Draw_Arrow(const SWave &w, const int k, const double price);
void Draw_Wave(const SWave &w);
void Draw_MarkWaveEnded(const SWave &w, const ENUM_WAVE_END_REASON r);
void Draw_Panel();
void Draw_Clear();
bool ST_Near(const double a, const double b, const double tol);
bool ST_Rel(const double a, const double b);
void ST_Report(const string name, const bool cond, const string detail, int &passed, int &total);
void ST_Bar(const int k, double &c, double &h, double &l);
datetime ST_Time(const int k);
void ST_FeedSeries(SInd &I, const int from, const int to, const bool negate);
bool ST_IndEqual(const SInd &A, const SInd &B);
void ST_Cfg(SScanCfg &cfg, const double adxMin, const double multMin);
void ST_Geometry(int &passed, int &total);
void ST_Sizing(int &passed, int &total);
void ST_TzNews(int &passed, int &total);
void ST_Indicators(int &passed, int &total);
void ST_Gates(int &passed, int &total);
void ST_CostRules(int &passed, int &total);
void ST_Snap(double &dst[]);
void ST_ClearUsed();
void ST_StepwiseArms(const MqlRates &rates[], const int n, const int maxWait, int &arms[]);
void ST_Replay(int &passed, int &total);
bool SelfTest_All();
bool Armed_NewBarChecks();
void State_Armed(const bool newBar);
void State_InPosition(const bool newBar);
void News_ApplyBE();
bool Val_WaveRiskPct(const double pct);
int Val_AccountRules(const bool isReal, const bool isTester, const bool allowReal, const bool addOn, const bool useNews, const bool closeWeekend, const bool testerDisableCap, const int lotPerEquity, const double minD, const double costToD, const int slVariant, const double stopPct, string &why);
bool Val_Fail(const string msg);
bool Init_ValidateInputs();
void Init_ResetGlobals();
int Init_Abort(const int code, const string msg);
void Init_LogSummary();

//+------------------------------------------------------------------+
//| Logger：分级日志（终端 + Common 文件夹日志文件）                 |
//| 格式：[TP37][INFO][2026.12.07 15:00:01][W12][WAVE_ARMED] ...     |
//+------------------------------------------------------------------+
string Log_LevelName(const ENUM_LOG_LEVEL lvl)
{
   if(lvl == LOG_ERROR) return "ERROR";
   if(lvl == LOG_INFO)  return "INFO";
   return "DEBUG";
}

// 实际输出一行
void Log_Emit(const string lvlName, const string tag, const string msg)
{
   string waveTag = "W-";
   if(g_wave.valid) waveTag = "W" + IntegerToString((long)g_wave.id);
   string line = "[TP37][" + lvlName + "][" + TimeToString(TimeCurrent(), TIME_DATE | TIME_SECONDS) + "][" + waveTag + "][" + tag + "] " + msg;
   Print(line);
   if(!g_fileLogEnabled || g_logHandle == INVALID_HANDLE) return;
   FileWrite(g_logHandle, line);
   if(!g_isTester) FileFlush(g_logHandle);
}

void Log_Write(const ENUM_LOG_LEVEL lvl, const string tag, const string msg)
{
   if((int)lvl > (int)InpLogLevel) return;
   Log_Emit(Log_LevelName(lvl), tag, msg);
}

// WARN：ENUM_LOG_LEVEL 没有 WARN 档。选择：WARN 不受 InpLogLevel 过滤（任何级别都输出），级别名显示为 WARN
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

// 同一 key 只记一次（最近 32 个 key 内）。用于「同一 Ei 同一原因只记一次日志」
bool Log_Once(const string key)
{
   int n = ArraySize(g_onceKeys);
   for(int i = 0; i < n; i++)
   {
      if(g_onceKeys[i] == key) return false;
   }
   if(n < 32)
   {
      ArrayResize(g_onceKeys, n + 1);
      g_onceKeys[n] = key;
   }
   else
   {
      if(g_oncePos < 0 || g_oncePos >= 32) g_oncePos = 0;
      g_onceKeys[g_oncePos] = key;
      g_oncePos++;
   }
   return true;
}

//+------------------------------------------------------------------+
//| 通用工具                                                         |
//+------------------------------------------------------------------+
string Util_P(const double price)              { return DoubleToString(price, _Digits); }
string Util_D(const double v, const int dg)    { return DoubleToString(v, dg); }
string Util_I(const long v)                    { return IntegerToString(v); }
string Util_T(const datetime t)                { return TimeToString(t, TIME_DATE | TIME_MINUTES); }
string Util_DirName(const int dir)             { return (dir > 0) ? "UP" : "DOWN"; }
string Util_B(const bool b)                    { return b ? "true" : "false"; }

// 指标值转字符串（EMPTY_VALUE 显示为 "-"）
string Util_V(const double v, const int dg)
{
   if(v == EMPTY_VALUE) return "-";
   return DoubleToString(v, dg);
}

// 刷新报价；失败或价格无效返回 false
bool Util_RefreshTick()
{
   MqlTick tk;
   ZeroMemory(tk);
   if(!SymbolInfoTick(_Symbol, tk) || tk.bid <= 0.0 || tk.ask <= 0.0)
   {
      g_tickValid = false;
      return false;
   }
   g_tick = tk;
   g_tickValid = true;
   return true;
}

// 当前点差（美元/盎司；黄金 1 美元 = 1.0 价格单位）。禁止用 points 表示点差
double Util_SpreadUSD()
{
   if(!g_tickValid) return 0.0;
   return MathMax(0.0, g_tick.ask - g_tick.bid) / g_pointPerUsd;
}

// 经纪商最小止损/挂单距离（价格单位）= STOPS_LEVEL * _Point
double Util_StopsDist()
{
   long lv = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   return (double)lv * _Point;
}

double Util_FreezeDist()
{
   long lv = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   return (double)lv * _Point;
}

// 价格对齐到最小变动价位
double Util_NormPrice(const double price)
{
   if(g_tickSize <= 0.0) return price;
   return NormalizeDouble(MathRound(price / g_tickSize) * g_tickSize, _Digits);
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

string Util_Lot(const double lots)             { return DoubleToString(lots, g_contractDigits); }

bool Util_DirAllowed(const int dir)
{
   if(InpDirMode == DIR_LONG_ONLY  && dir < 0) return false;
   if(InpDirMode == DIR_SHORT_ONLY && dir > 0) return false;
   return true;
}

// 终端与本 EA 是否允许自动交易、是否已连接（测试器内恒为 true）
bool Util_EnvOK()
{
   if(g_isTester) return true;
   if(TerminalInfoInteger(TERMINAL_CONNECTED) == 0) return false;
   if(TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) == 0) return false;
   if(MQLInfoInteger(MQL_TRADE_ALLOWED) == 0) return false;
   return true;
}

// 纯数字字符串 → 非负整数；含非数字字符则失败
bool Util_ParseUInt(const string s, int &value)
{
   value = 0;
   int len = StringLen(s);
   if(len < 1 || len > 9) return false;
   for(int i = 0; i < len; i++)
   {
      ushort ch = StringGetCharacter(s, i);
      if(ch < '0' || ch > '9') return false;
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
   datetime tt = StructToTime(dt);
   MqlDateTime chk;
   ZeroMemory(chk);
   TimeToStruct(tt, chk);
   if(chk.year != y || chk.mon != mo || chk.day != d) return false;   // 例如 2 月 31 日
   dayStart = tt;
   return true;
}

// "HH:MM" → 当日分钟数
bool Util_ParseHHMM(const string s, int &minutes)
{
   minutes = 0;
   string parts[];
   if(StringSplit(s, ':', parts) != 2) return false;
   int hh = 0, mm = 0;
   if(!Util_ParseUInt(parts[0], hh) || !Util_ParseUInt(parts[1], mm)) return false;
   if(hh > 23 || mm > 59) return false;
   minutes = hh * 60 + mm;
   return true;
}

// "yyyy.mm.dd HH:MM" → datetime
bool Util_ParseDateTime(const string s, datetime &tOut)
{
   tOut = 0;
   string txt = s;
   StringTrimLeft(txt);
   StringTrimRight(txt);
   int sp = StringFind(txt, " ");
   if(sp <= 0) return false;
   string ds = StringSubstr(txt, 0, sp);
   string ts = StringSubstr(txt, sp + 1);
   StringTrimLeft(ts);
   datetime day0 = 0;
   int mins = 0;
   if(!Util_ParseDate(ds, day0)) return false;
   if(!Util_ParseHHMM(ts, mins)) return false;
   tOut = (datetime)(day0 + (long)mins * 60);
   return true;
}

// HHMM 整数（如 1530）是否合法：小时 0–23、分钟 0–59
bool Util_ValidHHMM(const int hhmm)
{
   if(hhmm < 0) return false;
   int hh = hhmm / 100;
   int mm = hhmm % 100;
   return (hh >= 0 && hh <= 23 && mm >= 0 && mm <= 59);
}

//+------------------------------------------------------------------+
//| TimeZone：服务器时间 ↔ UTC ↔ 纽约本地钟（第 3.2 节）             |
//| 规则判断一律用 TimeCurrent() 推算，不用 PC 时钟                  |
//+------------------------------------------------------------------+
// 某年某月第 nth 个周日的日期（nth=-1 表示最后一个周日）
int Tz_SundayOfMonth(const int year, const int mon, const int nth)
{
   MqlDateTime dt;
   ZeroMemory(dt);
   dt.year = year;
   dt.mon = mon;
   dt.day = 1;
   datetime first = StructToTime(dt);
   MqlDateTime f;
   ZeroMemory(f);
   TimeToStruct(first, f);
   int firstSunday = 1 + ((7 - f.day_of_week) % 7);
   if(nth > 0) return firstSunday + (nth - 1) * 7;
   // 最后一个周日：从第一个周日起每次加 7，直到出月
   int daysInMonth = 31;
   if(mon == 4 || mon == 6 || mon == 9 || mon == 11) daysInMonth = 30;
   if(mon == 2) daysInMonth = ((year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)) ? 29 : 28;
   int d = firstSunday;
   while(d + 7 <= daysInMonth) d += 7;
   return d;
}

datetime Tz_MakeUtc(const int year, const int mon, const int day, const int hour)
{
   MqlDateTime dt;
   ZeroMemory(dt);
   dt.year = year;
   dt.mon = mon;
   dt.day = day;
   dt.hour = hour;
   return StructToTime(dt);
}

// 美国夏令时：3 月第 2 个周日 07:00 UTC 至 11 月第 1 个周日 06:00 UTC
bool Tz_IsUsDst(const datetime utc)
{
   MqlDateTime dt;
   ZeroMemory(dt);
   TimeToStruct(utc, dt);
   datetime st = Tz_MakeUtc(dt.year, 3, Tz_SundayOfMonth(dt.year, 3, 2), 7);
   datetime en = Tz_MakeUtc(dt.year, 11, Tz_SundayOfMonth(dt.year, 11, 1), 6);
   return (utc >= st && utc < en);
}

// 欧盟夏令时：3 月最后一个周日 01:00 UTC 至 10 月最后一个周日 01:00 UTC
bool Tz_IsEuDst(const datetime utc)
{
   MqlDateTime dt;
   ZeroMemory(dt);
   TimeToStruct(utc, dt);
   datetime st = Tz_MakeUtc(dt.year, 3, Tz_SundayOfMonth(dt.year, 3, -1), 1);
   datetime en = Tz_MakeUtc(dt.year, 10, Tz_SundayOfMonth(dt.year, 10, -1), 1);
   return (utc >= st && utc < en);
}

// 纯函数：服务器时间 → UTC（winter=冬令偏移小时，mode=ENUM_DST_MODE）
datetime Tz_ServerToUtcP(const datetime tsrv, const int winter, const int mode)
{
   datetime u0 = (datetime)(tsrv - (long)winter * 3600);
   bool dst = false;
   if(mode == (int)DST_US) dst = Tz_IsUsDst(u0);
   else if(mode == (int)DST_EU) dst = Tz_IsEuDst(u0);
   int off = winter + (dst ? 1 : 0);
   return (datetime)(tsrv - (long)off * 3600);
}

datetime Tz_ServerToUtc(const datetime tsrv)
{
   return Tz_ServerToUtcP(tsrv, InpBrokerGMTOffsetWinter, (int)InpBrokerDSTMode);
}

// 返回「把纽约本地钟的年月日时分秒写在 datetime 里」的编码
datetime Tz_UtcToNewYork(const datetime utc)
{
   return (datetime)(utc - 5 * 3600 + (Tz_IsUsDst(utc) ? 3600 : 0));
}

void Tz_NewYorkParts(const datetime tsrv, MqlDateTime &ny)
{
   TimeToStruct(Tz_UtcToNewYork(Tz_ServerToUtc(tsrv)), ny);
}

int Tz_HHMM(const MqlDateTime &ny)
{
   return ny.hour * 100 + ny.min;
}

// 「交易日钟」：纽约本地钟 + 7 小时，使纽约 17:00 成为交易日的 00:00
datetime Tz_TradeClock(const datetime tsrv)
{
   return (datetime)(Tz_UtcToNewYork(Tz_ServerToUtc(tsrv)) + 7 * 3600);
}

// 纽约 17:00 切换的交易日 YYYYMMDD（17:00 起算下一日）
int Tz_DayKey(const datetime tsrv)
{
   MqlDateTime dt;
   ZeroMemory(dt);
   TimeToStruct(Tz_TradeClock(tsrv), dt);
   return dt.year * 10000 + dt.mon * 100 + dt.day;
}

// 纽约周日 17:00 切换的周键：该交易日所在周的周一（交易日钟）的 YYYYMMDD
int Tz_WeekKey(const datetime tsrv)
{
   datetime tc = Tz_TradeClock(tsrv);
   MqlDateTime dt;
   ZeroMemory(dt);
   TimeToStruct(tc, dt);
   int back = (dt.day_of_week + 6) % 7;                   // 周一=0 … 周日=6
   datetime monday = (datetime)(tc - (long)back * 86400);
   MqlDateTime m;
   ZeroMemory(m);
   TimeToStruct(monday, m);
   return m.year * 10000 + m.mon * 100 + m.day;
}

// 本交易日开始（纽约 17:00）对应的服务器时间
datetime Tz_DayStartSrv(const datetime tsrv)
{
   long into = (long)Tz_TradeClock(tsrv) % 86400;
   return (datetime)(tsrv - into);
}

// 本周开始（纽约周日 17:00）对应的服务器时间
datetime Tz_WeekStartSrv(const datetime tsrv)
{
   datetime tc = Tz_TradeClock(tsrv);
   MqlDateTime dt;
   ZeroMemory(dt);
   TimeToStruct(tc, dt);
   int back = (dt.day_of_week + 6) % 7;
   long into = (long)tc % 86400;
   return (datetime)(tsrv - into - (long)back * 86400);
}

// OnInit 自检（第 3.2 节）：最近 10 根 D1 开盘换算成纽约本地应约等于 17:00（±5 分钟）
// 返回并写入 g_tzState：1=通过；0=对不齐；-1=D1 数据不足，暂无法自检
// 假设：10 根里至少 7 根对齐即视为通过（美/欧夏令时错位的那几周、周日短 K 线会造成个别不齐，此时 WARN）
bool Tz_InitSelfCheck()
{
   int checked = 0, aligned = 0;
   for(int i = 1; i <= 10; i++)
   {
      datetime t = iTime(_Symbol, PERIOD_D1, i);
      if(t <= 0) continue;
      MqlDateTime ny;
      ZeroMemory(ny);
      Tz_NewYorkParts(t, ny);
      int mins = ny.hour * 60 + ny.min;
      checked++;
      if(mins >= 17 * 60 - 5 && mins <= 17 * 60 + 5) aligned++;
   }
   if(checked < 5)
   {
      g_tzState = -1;
      Log_Warn("INIT", "时区自检：D1 数据不足（" + Util_I(checked) + " 根），暂时无法自检" + (g_isTester ? "（测试器：继续运行）" : "（非测试器：自检通过前不布防）"));
      return false;
   }
   if(aligned == checked)
   {
      g_tzState = 1;
      Log_Write(LOG_INFO, "INIT", "时区自检通过：最近 " + Util_I(checked) + " 根 D1 开盘均为纽约 17:00（±5 分钟）");
      return true;
   }
   if(aligned * 10 >= checked * 7)
   {
      g_tzState = 1;
      Log_Warn("INIT", "时区自检基本通过：" + Util_I(aligned) + "/" + Util_I(checked) + " 根 D1 开盘对齐纽约 17:00（个别不齐可能是夏令时切换周或周日短 K 线）");
      return true;
   }
   g_tzState = 0;
   string m = "时区自检失败：只有 " + Util_I(aligned) + "/" + Util_I(checked) + " 根 D1 开盘对齐纽约 17:00。请修改 InpBrokerGMTOffsetWinter / InpBrokerDSTMode";
   if(g_isTester) Log_Warn("INIT", m + "（测试器：继续运行，但纽约时段规则可能不准，结果须注明）");
   else Log_Write(LOG_ERROR, "INIT", m + "（非测试器：拒绝布防新波段，只管理已有持仓）");
   return false;
}

//+------------------------------------------------------------------+
//| StateStore：GlobalVariables 持久化（第 8.8 节）                  |
//+------------------------------------------------------------------+
string Store_Key(const string name)
{
   return TP37_GV_PREFIX + IntegerToString(InpMagic) + "_" + _Symbol + "_" + name;
}

void Store_Set(const string name, const double v)
{
   if(!g_useGV) return;
   GlobalVariableSet(Store_Key(name), v);
}

double Store_Get(const string name, const double def)
{
   string key = Store_Key(name);
   if(!GlobalVariableCheck(key)) return def;
   return GlobalVariableGet(key);
}

// 熔断与净值快照：单独一组，变化时立即写
void Store_SaveGuards()
{
   if(!g_useGV) return;
   Store_Set("dayKey", (double)g_dayKey);
   Store_Set("weekKey", (double)g_weekKey);
   Store_Set("dayEq", g_dayStartEquity);
   Store_Set("weekEq", g_weekStartEquity);
   Store_Set("peakEq", g_peakEquity);
   Store_Set("haltDay", g_haltedToday ? 1.0 : 0.0);
   Store_Set("haltWeek", g_haltedWeek ? 1.0 : 0.0);
   Store_Set("ddPause", g_ddPaused ? 1.0 : 0.0);
   Store_Set("killed", g_killed ? 1.0 : 0.0);
   Store_Set("consec", (double)g_consecLosses);
   Store_Set("wavesToday", (double)g_wavesToday);
   g_peakSaved = g_peakEquity;
}

// 保存全部状态（只在状态变化时调用，不在每个 tick 调用）
void Store_SaveAll()
{
   if(!g_useGV) return;
   Store_Set("ver", 120.0);
   Store_Set("tf", (double)(int)InpTimeframe);
   Store_Set("state", (double)(int)g_state);
   Store_Set("nextId", (double)g_nextWaveId);
   Store_Set("lastEnd", (double)(int)g_lastEndReason);
   Store_Set("pulled", g_pendPulled ? 1.0 : 0.0);
   Store_Set("groupSL", g_groupSL);
   Store_Set("groupTP", g_groupTP);
   Store_Set("recheck", g_recheckDone ? 1.0 : 0.0);
   Store_Set("firstFill", (double)g_firstFillTime);
   Store_Set("trailExt", g_trailExtreme);
   Store_SaveGuards();
   //--- 波段：全部几何、冻结的强度数据与计数
   Store_Set("w_valid", g_wave.valid ? 1.0 : 0.0);
   Store_Set("w_id", (double)g_wave.id);
   Store_Set("w_dir", (double)g_wave.dir);
   Store_Set("w_L", g_wave.L);
   Store_Set("w_H", g_wave.H);
   Store_Set("w_A", g_wave.A);
   Store_Set("w_st", (double)g_wave.startTime);
   Store_Set("w_et", (double)g_wave.endTime);
   Store_Set("w_liS", (double)g_wave.liShiftAtArm);
   Store_Set("w_eiS", (double)g_wave.eiShiftAtArm);
   Store_Set("w_nb", (double)g_wave.nb);
   Store_Set("w_atrArm", g_wave.atrAtArm);
   Store_Set("w_atrEi", g_wave.atrAtEi);
   Store_Set("w_g", (double)g_wave.gateG);
   Store_Set("w_adx", g_wave.adxG);
   Store_Set("w_pdi", g_wave.pdiG);
   Store_Set("w_mdi", g_wave.mdiG);
   Store_Set("w_slope", g_wave.slopeG);
   Store_Set("w_er", g_wave.erG);
   Store_Set("w_mult", g_wave.multEi);
   Store_Set("w_str", g_wave.strengthATR);
   Store_Set("w_er07", g_wave.er07);
   Store_Set("w_sl07", g_wave.slope07);
   Store_Set("w_E1", g_wave.E1);
   Store_Set("w_S", g_wave.S);
   Store_Set("w_D", g_wave.D);
   Store_Set("w_step", g_wave.step);
   Store_Set("w_armed", (double)g_wave.armedTime);
   Store_Set("w_nPlan", (double)g_wave.nPlanned);
   Store_Set("w_nMax", (double)g_wave.nMaxOrders);
   Store_Set("w_lot", g_wave.lot);
   Store_Set("w_entered", g_wave.entered ? 1.0 : 0.0);
   Store_Set("w_e0", g_wave.entry0Fill);
   Store_Set("w_budget", g_wave.budgetLoss);
   Store_Set("w_stress", g_wave.stressLoss);
   Store_Set("w_fc", (double)g_wave.filledCount);
   Store_Set("w_fv", g_wave.filledVolume);
   Store_Set("w_skip", (double)g_wave.skipMask);
   Store_Set("w_trailA", g_wave.trailActive ? 1.0 : 0.0);
   Store_Set("w_trailSL", g_wave.trailSL);
   Store_Set("w_safe", g_wave.safeMode ? 1.0 : 0.0);
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      string ks = IntegerToString(k);
      Store_Set("w_tk" + ks, (double)g_wave.pendingTickets[k]);
      Store_Set("lv_s" + ks, (double)g_lvState[k]);
      Store_Set("lv_v" + ks, g_lvVol[k]);
      Store_Set("lv_p" + ks, g_lvPrice[k]);
   }
   //--- 已用高点 / 已耗尽低点
   int ne = ArraySize(g_usedEi);
   Store_Set("uE_n", (double)ne);
   for(int i = 0; i < ne; i++)
   {
      string si = IntegerToString(i);
      Store_Set("uE_t" + si, (double)g_usedEi[i]);
      Store_Set("uE_d" + si, (double)g_usedEiDir[i]);
   }
   int nl = ArraySize(g_usedLi);
   Store_Set("uL_n", (double)nl);
   for(int j = 0; j < nl; j++)
   {
      string sj = IntegerToString(j);
      Store_Set("uL_t" + sj, (double)g_usedLi[j]);
      Store_Set("uL_d" + sj, (double)g_usedLiDir[j]);
      Store_Set("uL_c" + sj, (double)g_usedLiCnt[j]);
   }
}

// 读取全部状态；没有保存过返回 false
bool Store_LoadAll()
{
   if(!g_useGV) return false;
   if(!GlobalVariableCheck(Store_Key("ver"))) return false;
   g_state = (ENUM_EA_STATE)(int)Store_Get("state", 0.0);
   g_nextWaveId = (ulong)Store_Get("nextId", 1.0);
   if(g_nextWaveId == 0) g_nextWaveId = 1;
   g_lastEndReason = (ENUM_WAVE_END_REASON)(int)Store_Get("lastEnd", 0.0);
   g_pendPulled = (Store_Get("pulled", 0.0) > 0.5);
   g_groupSL = Store_Get("groupSL", 0.0);
   g_groupTP = Store_Get("groupTP", 0.0);
   g_recheckDone = (Store_Get("recheck", 0.0) > 0.5);
   g_firstFillTime = (datetime)(long)Store_Get("firstFill", 0.0);
   g_trailExtreme = Store_Get("trailExt", 0.0);
   g_dayKey = (int)Store_Get("dayKey", 0.0);
   g_weekKey = (int)Store_Get("weekKey", 0.0);
   g_dayStartEquity = Store_Get("dayEq", 0.0);
   g_weekStartEquity = Store_Get("weekEq", 0.0);
   g_peakEquity = Store_Get("peakEq", 0.0);
   g_peakSaved = g_peakEquity;
   g_haltedToday = (Store_Get("haltDay", 0.0) > 0.5);
   g_haltedWeek = (Store_Get("haltWeek", 0.0) > 0.5);
   g_ddPaused = (Store_Get("ddPause", 0.0) > 0.5);
   g_killed = (Store_Get("killed", 0.0) > 0.5);
   g_consecLosses = (int)Store_Get("consec", 0.0);
   g_wavesToday = (int)Store_Get("wavesToday", 0.0);
   ZeroMemory(g_wave);
   g_wave.valid = (Store_Get("w_valid", 0.0) > 0.5);
   g_wave.id = (ulong)Store_Get("w_id", 0.0);
   g_wave.dir = (int)Store_Get("w_dir", 0.0);
   g_wave.L = Store_Get("w_L", 0.0);
   g_wave.H = Store_Get("w_H", 0.0);
   g_wave.A = Store_Get("w_A", 0.0);
   g_wave.startTime = (datetime)(long)Store_Get("w_st", 0.0);
   g_wave.endTime = (datetime)(long)Store_Get("w_et", 0.0);
   g_wave.liShiftAtArm = (int)Store_Get("w_liS", 0.0);
   g_wave.eiShiftAtArm = (int)Store_Get("w_eiS", 0.0);
   g_wave.nb = (int)Store_Get("w_nb", 0.0);
   g_wave.atrAtArm = Store_Get("w_atrArm", 0.0);
   g_wave.atrAtEi = Store_Get("w_atrEi", 0.0);
   g_wave.gateG = (int)Store_Get("w_g", 0.0);
   g_wave.adxG = Store_Get("w_adx", 0.0);
   g_wave.pdiG = Store_Get("w_pdi", 0.0);
   g_wave.mdiG = Store_Get("w_mdi", 0.0);
   g_wave.slopeG = Store_Get("w_slope", 0.0);
   g_wave.erG = Store_Get("w_er", 0.0);
   g_wave.multEi = Store_Get("w_mult", 0.0);
   g_wave.strengthATR = Store_Get("w_str", 0.0);
   g_wave.er07 = Store_Get("w_er07", 0.0);
   g_wave.slope07 = Store_Get("w_sl07", 0.0);
   g_wave.E1 = Store_Get("w_E1", 0.0);
   g_wave.S = Store_Get("w_S", 0.0);
   g_wave.D = Store_Get("w_D", 0.0);
   g_wave.step = Store_Get("w_step", 0.0);
   g_wave.armedTime = (datetime)(long)Store_Get("w_armed", 0.0);
   g_wave.nPlanned = (int)Store_Get("w_nPlan", 0.0);
   g_wave.nMaxOrders = (int)Store_Get("w_nMax", 0.0);
   g_wave.lot = Store_Get("w_lot", 0.0);
   g_wave.entered = (Store_Get("w_entered", 0.0) > 0.5);
   g_wave.entry0Fill = Store_Get("w_e0", 0.0);
   g_wave.budgetLoss = Store_Get("w_budget", 0.0);
   g_wave.stressLoss = Store_Get("w_stress", 0.0);
   g_wave.filledCount = (int)Store_Get("w_fc", 0.0);
   g_wave.filledVolume = Store_Get("w_fv", 0.0);
   g_wave.skipMask = (int)Store_Get("w_skip", 0.0);
   g_wave.trailActive = (Store_Get("w_trailA", 0.0) > 0.5);
   g_wave.trailSL = Store_Get("w_trailSL", 0.0);
   g_wave.safeMode = (Store_Get("w_safe", 0.0) > 0.5);
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      string ks = IntegerToString(k);
      g_wave.pendingTickets[k] = (ulong)Store_Get("w_tk" + ks, 0.0);
      g_lvState[k] = (int)Store_Get("lv_s" + ks, 0.0);
      g_lvVol[k] = Store_Get("lv_v" + ks, 0.0);
      g_lvPrice[k] = Store_Get("lv_p" + ks, 0.0);
   }
   int ne = (int)Store_Get("uE_n", 0.0);
   if(ne < 0) ne = 0;
   if(ne > TP37_USED_MAX) ne = TP37_USED_MAX;
   ArrayResize(g_usedEi, ne);
   ArrayResize(g_usedEiDir, ne);
   for(int i = 0; i < ne; i++)
   {
      string si = IntegerToString(i);
      g_usedEi[i] = (datetime)(long)Store_Get("uE_t" + si, 0.0);
      g_usedEiDir[i] = (int)Store_Get("uE_d" + si, 0.0);
   }
   int nl = (int)Store_Get("uL_n", 0.0);
   if(nl < 0) nl = 0;
   if(nl > TP37_USED_MAX) nl = TP37_USED_MAX;
   ArrayResize(g_usedLi, nl);
   ArrayResize(g_usedLiDir, nl);
   ArrayResize(g_usedLiCnt, nl);
   for(int j = 0; j < nl; j++)
   {
      string sj = IntegerToString(j);
      g_usedLi[j] = (datetime)(long)Store_Get("uL_t" + sj, 0.0);
      g_usedLiDir[j] = (int)Store_Get("uL_d" + sj, 0.0);
      g_usedLiCnt[j] = (int)Store_Get("uL_c" + sj, 0.0);
   }
   return true;
}

//+------------------------------------------------------------------+
//| InstanceLock：单实例锁（同 魔术号+品种 只允许一个存活实例）      |
//| 偏离文档伪代码的说明：文档用 TimeCurrent()-GlobalVariableTime()  |
//| 判断存活，但 GlobalVariableTime 是 PC 本地钟、且 Check/Get 也会  |
//| 刷新它，与服务器时间相减不可靠。这里改为另存一个心跳 GV，        |
//| 值为 GetTickCount64()（本机单调毫秒），同一台电脑上各实例可比。  |
//+------------------------------------------------------------------+
bool Lock_Acquire()
{
   string key = Store_Key("LOCK");
   string hbKey = Store_Key("LOCK_HB");
   double me = (double)ChartID();
   long nowMs = (long)GetTickCount64();
   if(GlobalVariableCheck(key))
   {
      double owner = GlobalVariableGet(key);
      if(owner != me)
      {
         long hb = (long)GlobalVariableGet(hbKey);
         long age = nowMs - hb;
         if(GlobalVariableCheck(hbKey) && age >= 0 && age < (long)TP37_LOCK_TTL_SEC * 1000)
         {
            Log_Write(LOG_ERROR, "LOCK", "another instance alive：同魔术号+品种已有存活实例（心跳 " + Util_I(age / 1000) + " 秒前），拒绝启动");
            return false;
         }
         Log_Warn("LOCK", "发现过期的实例锁（无心跳超过 " + Util_I((long)TP37_LOCK_TTL_SEC) + " 秒），接管");
      }
   }
   GlobalVariableSet(key, me);
   GlobalVariableSet(hbKey, (double)nowMs);
   g_lockHeld = true;
   g_lockLost = false;
   g_lockBeatMs = nowMs;
   g_lockHeartbeat = TimeCurrent();
   return true;
}

// 刷新心跳（OnTick / OnTimer 调用；按本机时钟每 5 秒最多写一次）
void Lock_Heartbeat()
{
   if(!g_lockHeld) return;
   long nowMs = (long)GetTickCount64();
   if(nowMs >= g_lockBeatMs && nowMs - g_lockBeatMs < 5000) return;
   g_lockBeatMs = nowMs;
   string key = Store_Key("LOCK");
   double me = (double)ChartID();
   if(GlobalVariableCheck(key) && GlobalVariableGet(key) != me)
   {
      if(!g_lockLost) Log_Write(LOG_ERROR, "LOCK", "实例锁已被另一个图表接管：本实例停止布防，只管理已有持仓");
      g_lockLost = true;
      return;
   }
   GlobalVariableSet(key, me);
   GlobalVariableSet(Store_Key("LOCK_HB"), (double)nowMs);
   g_lockHeartbeat = TimeCurrent();
}

void Lock_Release()
{
   if(!g_lockHeld) return;
   string key = Store_Key("LOCK");
   double me = (double)ChartID();
   if(GlobalVariableCheck(key) && GlobalVariableGet(key) == me)
   {
      GlobalVariableDel(key);
      GlobalVariableDel(Store_Key("LOCK_HB"));
   }
   g_lockHeld = false;
}

//+------------------------------------------------------------------+
//| 持仓、挂单与历史工具（一律按 魔术号 + 品种 过滤）                |
//+------------------------------------------------------------------+
int Pos_Collect(ulong &tickets[])
{
   ArrayResize(tickets, 0);
   int n = 0;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong tk = PositionGetTicket(i);            // 同时选中该持仓
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      ArrayResize(tickets, n + 1);
      tickets[n] = tk;
      n++;
   }
   return n;
}

// 本 EA 的未成交挂单
int Ord_Collect(ulong &tickets[])
{
   ArrayResize(tickets, 0);
   int n = 0;
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      ulong tk = OrderGetTicket(i);               // 同时选中该挂单
      if(tk == 0) continue;
      if(OrderGetString(ORDER_SYMBOL) != _Symbol) continue;
      if(OrderGetInteger(ORDER_MAGIC) != InpMagic) continue;
      ArrayResize(tickets, n + 1);
      tickets[n] = tk;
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
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      double v = PositionGetDouble(POSITION_VOLUME);
      sumPV += PositionGetDouble(POSITION_PRICE_OPEN) * v;
      volume += v;
      floating += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      count++;
   }
   if(volume > 0.0) avg = sumPV / volume;
}

// 收集 fromTime 以来本 EA（魔术号+品种）开仓成交对应的持仓 ID。调用前须已 HistorySelect
int Hist_CollectIds(long &ids[])
{
   ArrayResize(ids, 0);
   int nIds = 0;
   int total = HistoryDealsTotal();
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
   return nIds;
}

// 汇总 fromTime 以来本 EA 持仓的成交：已实现盈亏、最近一笔出场成交的价格与原因
// 先用 IN 成交（魔术号匹配）收集持仓 ID，再按持仓 ID 匹配出场成交（服务器 SL/TP 成交的魔术号不一定可靠）
void Hist_Summary(const datetime fromTime, double &pnl, double &lastOutPrice, ENUM_DEAL_REASON &lastReason, bool &foundOut)
{
   pnl = 0.0;
   lastOutPrice = 0.0;
   lastReason = DEAL_REASON_CLIENT;
   foundOut = false;
   if(!HistorySelect(fromTime, (datetime)(TimeCurrent() + 86400))) return;
   long ids[];
   int nIds = Hist_CollectIds(ids);
   if(nIds <= 0) return;
   int total = HistoryDealsTotal();
   datetime lastTime = 0;
   for(int k = 0; k < total; k++)
   {
      ulong tk = HistoryDealGetTicket(k);
      if(tk == 0) continue;
      if(HistoryDealGetString(tk, DEAL_SYMBOL) != _Symbol) continue;
      long pid2 = HistoryDealGetInteger(tk, DEAL_POSITION_ID);
      bool mine = false;
      for(int m = 0; m < nIds; m++)
      {
         if(ids[m] == pid2) { mine = true; break; }
      }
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

// 自 fromTime 起本 EA 的已实现盈亏（profit+swap+commission+fee）。
// 为覆盖「更早开仓、fromTime 之后才平仓」的持仓，持仓 ID 向前多取 30 天
double Hist_RealizedSince(const datetime fromTime)
{
   datetime selFrom = (datetime)(fromTime - 30 * 86400);
   if(!HistorySelect(selFrom, (datetime)(TimeCurrent() + 86400))) return 0.0;
   long ids[];
   int nIds = Hist_CollectIds(ids);
   if(nIds <= 0) return 0.0;
   double sum = 0.0;
   int total = HistoryDealsTotal();
   for(int k = 0; k < total; k++)
   {
      ulong tk = HistoryDealGetTicket(k);
      if(tk == 0) continue;
      if(HistoryDealGetString(tk, DEAL_SYMBOL) != _Symbol) continue;
      if((datetime)HistoryDealGetInteger(tk, DEAL_TIME) < fromTime) continue;
      long pid = HistoryDealGetInteger(tk, DEAL_POSITION_ID);
      bool mine = false;
      for(int m = 0; m < nIds; m++)
      {
         if(ids[m] == pid) { mine = true; break; }
      }
      if(!mine) continue;
      sum += HistoryDealGetDouble(tk, DEAL_PROFIT) + HistoryDealGetDouble(tk, DEAL_SWAP) +
             HistoryDealGetDouble(tk, DEAL_COMMISSION) + HistoryDealGetDouble(tk, DEAL_FEE);
   }
   return sum;
}

// 某张订单的实际成交量与成交均价（按该订单的成交记录）
bool Ord_FillInfo(const ulong orderTicket, const long positionId, double &vol, double &price)
{
   vol = 0.0;
   price = 0.0;
   if(positionId <= 0) return false;
   if(!HistorySelectByPosition(positionId)) return false;
   int total = HistoryDealsTotal();
   double sumPV = 0.0;
   for(int i = 0; i < total; i++)
   {
      ulong dk = HistoryDealGetTicket(i);
      if(dk == 0) continue;
      if((ulong)HistoryDealGetInteger(dk, DEAL_ORDER) != orderTicket) continue;
      double v = HistoryDealGetDouble(dk, DEAL_VOLUME);
      vol += v;
      sumPV += v * HistoryDealGetDouble(dk, DEAL_PRICE);
   }
   if(vol <= 0.0) return false;
   price = sumPV / vol;
   return true;
}

// 探测一张限价单的状态：0=仍挂着且未成交；1=部分成交且仍挂着；2=已成交（全部或剩余已取消）；
// 3=已不存在且没有成交（被撤销/过期/拒绝）；-1=暂时查不到（历史尚未同步，下个 tick 再看）
int Ord_Probe(const ulong ticket, double &vol, double &price)
{
   vol = 0.0;
   price = 0.0;
   if(ticket == 0) return 3;
   if(OrderSelect(ticket))
   {
      double vi = OrderGetDouble(ORDER_VOLUME_INITIAL);
      double vc = OrderGetDouble(ORDER_VOLUME_CURRENT);
      long pid = OrderGetInteger(ORDER_POSITION_ID);
      double filled = vi - vc;
      if(filled > g_volStep * 0.5)
      {
         double fv = 0.0, fp = 0.0;
         if(Ord_FillInfo(ticket, (pid > 0) ? pid : (long)ticket, fv, fp)) { vol = fv; price = fp; }
         else { vol = filled; price = OrderSelect(ticket) ? OrderGetDouble(ORDER_PRICE_OPEN) : 0.0; }
         return 1;
      }
      return 0;
   }
   if(HistoryOrderSelect(ticket))
   {
      ENUM_ORDER_STATE st = (ENUM_ORDER_STATE)HistoryOrderGetInteger(ticket, ORDER_STATE);
      double vi2 = HistoryOrderGetDouble(ticket, ORDER_VOLUME_INITIAL);
      double vc2 = HistoryOrderGetDouble(ticket, ORDER_VOLUME_CURRENT);
      long pid2 = HistoryOrderGetInteger(ticket, ORDER_POSITION_ID);
      double pxOrder = HistoryOrderGetDouble(ticket, ORDER_PRICE_OPEN);
      double filled2 = vi2 - vc2;
      if(st == ORDER_STATE_FILLED || st == ORDER_STATE_PARTIAL || filled2 > g_volStep * 0.5)
      {
         double fv2 = 0.0, fp2 = 0.0;
         if(Ord_FillInfo(ticket, (pid2 > 0) ? pid2 : (long)ticket, fv2, fp2)) { vol = fv2; price = fp2; }
         else { vol = (filled2 > 0.0) ? filled2 : vi2; price = pxOrder; }
         return 2;
      }
      return 3;
   }
   // 对冲账户：持仓号 = 开仓订单号，作为兜底
   if(PositionSelectByTicket(ticket))
   {
      vol = PositionGetDouble(POSITION_VOLUME);
      price = PositionGetDouble(POSITION_PRICE_OPEN);
      return 2;
   }
   return -1;
}

//+------------------------------------------------------------------+
//| TradeExec：带重试的挂单/开仓/平仓/改单                           |
//| 底线 R2：任何开仓或挂单请求的 SL 都必须 > 0，否则不发送          |
//+------------------------------------------------------------------+
bool Trade_IsRetryable(const uint retcode)
{
   return (retcode == TRADE_RETCODE_REQUOTE || retcode == TRADE_RETCODE_PRICE_CHANGED ||
           retcode == TRADE_RETCODE_PRICE_OFF || retcode == TRADE_RETCODE_TIMEOUT ||
           retcode == TRADE_RETCODE_CONNECTION || retcode == TRADE_RETCODE_TOO_MANY_REQUESTS);
}

// 限价挂单（dir>0 买入限价，dir<0 卖出限价）。下单即带 SL=统一止损价、TP（可为 0）
bool Trade_PlaceLimit(const int dir, const double lots, const double price, const double sl, const double tp,
                      const string comment, ulong &ticket)
{
   ticket = 0;
   if(lots <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "LIMIT 拒绝: 手数<=0");
      return false;
   }
   if(sl <= 0.0 || (dir > 0 && sl >= price) || (dir < 0 && sl <= price))
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "LIMIT 拒绝: 止损价无效（底线 R2，不挂无止损单）price=" + Util_P(price) + " sl=" + Util_P(sl));
      return false;
   }
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      bool ok = false;
      if(dir > 0) ok = g_trade.BuyLimit(lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, comment);
      else        ok = g_trade.SellLimit(lots, price, _Symbol, sl, tp, ORDER_TIME_GTC, 0, comment);
      uint rc = g_trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED))
      {
         ticket = g_trade.ResultOrder();
         if(ticket > 0) return true;
      }
      Log_Write(LOG_ERROR, "TRADE_ERR", "LIMIT " + Util_DirName(dir) + " lot=" + Util_Lot(lots) + " price=" + Util_P(price) + " sl=" + Util_P(sl) +
                " tp=" + Util_P(tp) + " retcode=" + Util_I((long)rc) + " " + g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

bool Trade_BuyLimit(const double lots, const double price, const double sl, const double tp, const string comment, ulong &ticket)
{
   return Trade_PlaceLimit(1, lots, price, sl, tp, comment, ticket);
}

bool Trade_SellLimit(const double lots, const double price, const double sl, const double tp, const string comment, ulong &ticket)
{
   return Trade_PlaceLimit(-1, lots, price, sl, tp, comment, ticket);
}

// 市价开仓（仅 ENTRY_MARKET 对照模式）。请求里直接带 SL，没有「先下单后补 SL」的路径
bool Trade_OpenMarket(const int dir, const double lots, const double sl, const double tp, const string comment,
                      ulong &ticket, double &fillPrice, double &fillVol)
{
   ticket = 0;
   fillPrice = 0.0;
   fillVol = 0.0;
   if(lots <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 拒绝: 手数<=0");
      return false;
   }
   if(sl <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 拒绝: 没有止损价（底线 R2，不下无止损单）");
      return false;
   }
   double minDist = Util_StopsDist();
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
         Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN 拒绝: SL 方向错误或不满足经纪商最小距离 sl=" + Util_P(sl) + " ref=" + Util_P(slRef));
         return false;
      }
      double tpSend = tp;
      if(tpSend > 0.0)
      {
         double tpDist = (dir > 0) ? (tpSend - slRef) : (slRef - tpSend);
         if(tpDist <= minDist) tpSend = 0.0;       // 服务器 TP 不合法则不带，由 EA 软判断
      }
      bool ok = false;
      if(dir > 0) ok = g_trade.Buy(lots, _Symbol, 0.0, sl, tpSend, comment);
      else        ok = g_trade.Sell(lots, _Symbol, 0.0, sl, tpSend, comment);
      uint rc = g_trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL))
      {
         fillPrice = g_trade.ResultPrice();
         fillVol = g_trade.ResultVolume();          // 实际成交手数（部分成交不补足）
         ticket = g_trade.ResultOrder();
         if(fillPrice <= 0.0)
         {
            ulong deal = g_trade.ResultDeal();
            if(deal > 0 && HistoryDealSelect(deal)) fillPrice = HistoryDealGetDouble(deal, DEAL_PRICE);
         }
         if(fillPrice <= 0.0) fillPrice = refPrice;
         if(fillVol <= 0.0) fillVol = lots;
         Util_RefreshTick();
         return true;
      }
      Log_Write(LOG_ERROR, "TRADE_ERR", "OPEN " + Util_DirName(dir) + " lot=" + Util_Lot(lots) + " sl=" + Util_P(sl) + " tp=" + Util_P(tpSend) +
                " retcode=" + Util_I((long)rc) + " " + g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

// 平掉一张持仓；已不存在视为成功
bool Trade_Close(const ulong ticket)
{
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      if(!PositionSelectByTicket(ticket)) return true;
      bool ok = g_trade.PositionClose(ticket);
      uint rc = g_trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED || rc == TRADE_RETCODE_DONE_PARTIAL)) return true;
      Log_Write(LOG_ERROR, "TRADE_ERR", "CLOSE ticket=" + Util_I((long)ticket) + " retcode=" + Util_I((long)rc) + " " +
                g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

// 修改持仓 SL/TP。底线 R2：绝不把 SL 改成 0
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

// 修改挂单的 SL/TP（挂单价不变：一根 K 线内不改挂单价）。SL 不允许为 0
bool Trade_ModifyOrder(const ulong ticket, const double sl, const double tp)
{
   if(sl <= 0.0)
   {
      Log_Write(LOG_ERROR, "TRADE_ERR", "ORDER_MODIFY 拒绝: 不允许把 SL 设为 0 ticket=" + Util_I((long)ticket));
      return false;
   }
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      if(!OrderSelect(ticket)) return false;
      double px = OrderGetDouble(ORDER_PRICE_OPEN);
      bool ok = g_trade.OrderModify(ticket, px, sl, tp, ORDER_TIME_GTC, 0);
      uint rc = g_trade.ResultRetcode();
      if(rc == TRADE_RETCODE_NO_CHANGES) return true;
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED)) return true;
      Log_Write(LOG_ERROR, "TRADE_ERR", "ORDER_MODIFY ticket=" + Util_I((long)ticket) + " sl=" + Util_P(sl) + " tp=" + Util_P(tp) +
                " retcode=" + Util_I((long)rc) + " " + g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

// 撤销一张挂单；已不在挂单列表视为成功
bool Trade_DeleteOrder(const ulong ticket)
{
   for(int attempt = 0; attempt <= InpMaxOrderRetries; attempt++)
   {
      if(!OrderSelect(ticket)) return true;
      bool ok = g_trade.OrderDelete(ticket);
      uint rc = g_trade.ResultRetcode();
      if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_PLACED)) return true;
      Log_Write(LOG_ERROR, "TRADE_ERR", "ORDER_DELETE ticket=" + Util_I((long)ticket) + " retcode=" + Util_I((long)rc) + " " +
                g_trade.ResultRetcodeDescription() + " attempt=" + Util_I(attempt + 1));
      if(!Trade_IsRetryable(rc)) break;
      Sleep(200);
   }
   return false;
}

//+------------------------------------------------------------------+
//| TrendScanner（一）：指标自算（第 3.3.2 节）                      |
//| ATR = TR 的简单平均；Wilder ADX/DI；EMA（前 p 根 SMA 为种子）    |
//| 全部在 EA 内自写，不使用任何内置指标句柄                         |
//+------------------------------------------------------------------+
void Ind_Reset(SInd &I, const bool mirror)
{
   I.n = 0;
   I.base = 0;
   I.sTR = 0.0;
   I.sPDM = 0.0;
   I.sMDM = 0.0;
   I.dxSum = 0.0;
   I.mirror = mirror;
   ArrayResize(I.t, 0);
   ArrayResize(I.o, 0);
   ArrayResize(I.h, 0);
   ArrayResize(I.l, 0);
   ArrayResize(I.c, 0);
   ArrayResize(I.tr, 0);
   ArrayResize(I.atr, 0);
   ArrayResize(I.pdi, 0);
   ArrayResize(I.mdi, 0);
   ArrayResize(I.adx, 0);
   ArrayResize(I.ema, 0);
   ArrayResize(I.slope, 0);
}

// 丢弃数组前端（省内存）。只移动数据，不重新播种；绝对序号 = base + k 保持不变
void Ind_Trim(SInd &I)
{
   int drop = I.n - TP37_IND_KEEP;
   if(drop <= 0) return;
   int keep = I.n - drop;
   for(int i = 0; i < keep; i++)
   {
      int s = i + drop;
      I.t[i] = I.t[s];
      I.o[i] = I.o[s];
      I.h[i] = I.h[s];
      I.l[i] = I.l[s];
      I.c[i] = I.c[s];
      I.tr[i] = I.tr[s];
      I.atr[i] = I.atr[s];
      I.pdi[i] = I.pdi[s];
      I.mdi[i] = I.mdi[s];
      I.adx[i] = I.adx[s];
      I.ema[i] = I.ema[s];
      I.slope[i] = I.slope[s];
   }
   I.n = keep;
   I.base += drop;
}

// 喂入一根已收盘 K 线（纯函数版本：周期由参数给出，自测直接调用）
// pMa<=0 时不计算 EMA 与斜率（STRAT_07 模式不读取 07b 的均线参数）
void Ind_FeedCore(SInd &I, const datetime t, const double rawO, const double rawH, const double rawL, const double rawC,
                  const int pAtr, const int pAdx, const int pMa, const int sb)
{
   if(I.n >= TP37_IND_TRIM_AT) Ind_Trim(I);
   int k = I.n;
   int ka = I.base + k;                      // 绝对序号（第 3.3.1 节的 k）
   int sz = k + 1;
   ArrayResize(I.t, sz, 1024);
   ArrayResize(I.o, sz, 1024);
   ArrayResize(I.h, sz, 1024);
   ArrayResize(I.l, sz, 1024);
   ArrayResize(I.c, sz, 1024);
   ArrayResize(I.tr, sz, 1024);
   ArrayResize(I.atr, sz, 1024);
   ArrayResize(I.pdi, sz, 1024);
   ArrayResize(I.mdi, sz, 1024);
   ArrayResize(I.adx, sz, 1024);
   ArrayResize(I.ema, sz, 1024);
   ArrayResize(I.slope, sz, 1024);
   //--- 坐标：空头取负并交换高低（h'=−Low, l'=−High, c'=−Close）
   double hh = rawH, ll = rawL, cc = rawC, oo = rawO;
   if(I.mirror)
   {
      hh = -rawL;
      ll = -rawH;
      cc = -rawC;
      oo = -rawO;
   }
   I.t[k] = t;
   I.o[k] = oo;
   I.h[k] = hh;
   I.l[k] = ll;
   I.c[k] = cc;
   I.tr[k] = EMPTY_VALUE;
   I.atr[k] = EMPTY_VALUE;
   I.pdi[k] = EMPTY_VALUE;
   I.mdi[k] = EMPTY_VALUE;
   I.adx[k] = EMPTY_VALUE;
   I.ema[k] = EMPTY_VALUE;
   I.slope[k] = EMPTY_VALUE;
   if(ka >= 1 && k >= 1)
   {
      //--- TR
      double pc = I.c[k - 1];
      double tr = hh - ll;
      double a1 = MathAbs(hh - pc);
      double a2 = MathAbs(ll - pc);
      if(a1 > tr) tr = a1;
      if(a2 > tr) tr = a2;
      I.tr[k] = tr;
      //--- +DM / −DM
      double up = hh - I.h[k - 1];
      double dn = I.l[k - 1] - ll;
      double pdm = (up > dn && up > 0.0) ? up : 0.0;
      double mdm = (dn > up && dn > 0.0) ? dn : 0.0;
      //--- Wilder 平滑和：S[p] = x[1]+…+x[p]；之后 S = S − S/p + x
      if(ka <= pAdx)
      {
         I.sTR += tr;
         I.sPDM += pdm;
         I.sMDM += mdm;
      }
      else
      {
         I.sTR = I.sTR - I.sTR / (double)pAdx + tr;
         I.sPDM = I.sPDM - I.sPDM / (double)pAdx + pdm;
         I.sMDM = I.sMDM - I.sMDM / (double)pAdx + mdm;
      }
      if(ka >= pAdx)
      {
         double pdi = 0.0, mdi = 0.0;
         if(I.sTR > 0.0)
         {
            pdi = 100.0 * I.sPDM / I.sTR;
            mdi = 100.0 * I.sMDM / I.sTR;
         }
         I.pdi[k] = pdi;
         I.mdi[k] = mdi;
         double den = pdi + mdi;
         double dx = (den > 0.0) ? (100.0 * MathAbs(pdi - mdi) / den) : 0.0;      // 分母为 0 时 DX=0
         if(ka <= 2 * pAdx - 1)
         {
            I.dxSum += dx;
            if(ka == 2 * pAdx - 1) I.adx[k] = I.dxSum / (double)pAdx;             // ADX 首值
         }
         else if(I.adx[k - 1] != EMPTY_VALUE)
         {
            I.adx[k] = (I.adx[k - 1] * (double)(pAdx - 1) + dx) / (double)pAdx;
         }
      }
      //--- ATR：最近 pAtr 根 TR 的简单平均（ka ≥ pAtr 才有值）
      if(ka >= pAtr && k >= pAtr)
      {
         double sum = 0.0;
         for(int j = k - pAtr + 1; j <= k; j++) sum += I.tr[j];
         I.atr[k] = sum / (double)pAtr;
      }
   }
   //--- EMA：种子 = 前 pMa 根收盘的简单平均
   if(pMa > 0)
   {
      if(ka == pMa - 1 && k >= pMa - 1)
      {
         double s0 = 0.0;
         for(int j2 = k - pMa + 1; j2 <= k; j2++) s0 += I.c[j2];
         I.ema[k] = s0 / (double)pMa;
      }
      else if(ka >= pMa && k >= 1 && I.ema[k - 1] != EMPTY_VALUE)
      {
         I.ema[k] = I.ema[k - 1] + 2.0 / (double)(pMa + 1) * (cc - I.ema[k - 1]);
      }
      //--- 斜率（ATR/根）
      if(sb > 0 && ka >= pMa - 1 + sb && k >= sb && I.ema[k] != EMPTY_VALUE && I.ema[k - sb] != EMPTY_VALUE &&
         I.atr[k] != EMPTY_VALUE && I.atr[k] > 0.0)
      {
         I.slope[k] = (I.ema[k] - I.ema[k - sb]) / ((double)sb * I.atr[k]);
      }
   }
   I.n = sz;
}

// 带开盘价的喂入（实盘与重放走这一条：开盘价只用于数据缺口守卫）
void Ind_FeedBar(SInd &I, const datetime t, const double rawO, const double rawH, const double rawL, const double rawC)
{
   Ind_FeedCore(I, t, rawO, rawH, rawL, rawC, g_cfg.pAtr, g_cfg.pAdx, g_cfg.pMa, g_cfg.sb);
}

// 文档签名（第 8.2 节）：没有开盘价时以收盘价代替（缺口守卫对该根不生效）
void Ind_Feed(SInd &I, const datetime t, const double rawH, const double rawL, const double rawC)
{
   Ind_FeedCore(I, t, rawC, rawH, rawL, rawC, g_cfg.pAtr, g_cfg.pAdx, g_cfg.pMa, g_cfg.sb);
}

// 腿的效率比：|c'[Ei]−c'[Li]| / Σ|c'[k]−c'[k−1]|（k=Li+1..Ei）
double Ind_ERLeg(const SInd &I, const int li, const int ei)
{
   if(li < 0 || ei <= li || ei >= I.n) return 0.0;
   double path = 0.0;
   for(int k = li + 1; k <= ei; k++) path += MathAbs(I.c[k] - I.c[k - 1]);
   if(path <= 0.0) return 0.0;
   return MathAbs(I.c[ei] - I.c[li]) / path;
}

// 固定窗口效率比（研究项 InpGateERWin=10）：以 g 结尾的 win 根
double Ind_ERWin(const SInd &I, const int g, const int win)
{
   if(win <= 0 || g - win < 0 || g >= I.n) return 0.0;
   return Ind_ERLeg(I, g - win, g);
}

//+------------------------------------------------------------------+
//| TrendScanner（二）：趋势判定（第 3.3.3–3.3.5、3.3.8 节）         |
//+------------------------------------------------------------------+
void Gate_Clear(SGate &out)
{
   out.pass = false;
   out.failWhy = "";
   out.g = -1;
   out.adx = 0.0;
   out.pdi = 0.0;
   out.mdi = 0.0;
   out.mult = 0.0;
   out.er = 0.0;
   out.slope = 0.0;
   out.atrEi = 0.0;
}

// 07b 四指标按数值判定（纯函数）。顺序固定，只记录第一个失败项；四项必须全部通过，没有「4 选 3」。
// 阈值恰好相等：ADX/倍数/ER/斜率 视为通过（≥），+DI==−DI 视为不通过（>）；容差 1e-12
bool Gate07B_Eval(const int nb, const double adx, const double pdi, const double mdi, const double mult, const double er,
                  const double slope, const int minBars, const double adxMin, const double multMin, const double erMin,
                  const double slopeMin, string &failWhy)
{
   failWhy = "";
   if(nb < minBars)                              { failWhy = "NB"; return false; }
   if(adx < adxMin - TP37_EPS)                   failWhy = "ADX";
   if(failWhy == "" && pdi - mdi <= TP37_EPS)    failWhy = "DI";
   if(failWhy == "" && mult < multMin - TP37_EPS) failWhy = "MULT";
   if(failWhy == "" && er < erMin - TP37_EPS)    failWhy = "ER";
   if(failWhy == "" && slope < slopeMin - TP37_EPS) failWhy = "SLOPE";
   return (failWhy == "");
}

// 07（v1.1 原版）按数值判定（纯函数）：A≥minRange×ATR14[1]、nb≥minBars、ER≥minER、(A/ATR)/nb≥minSlope；
// adxMin07>0 时再加 ADX[1]≥adxMin07 且 DI 同向。这里不读取任何 07b 阈值
bool Gate07_Eval(const double A, const double atr1, const int nb, const double er, const int minBars,
                 const double minRange, const double minER, const double minSlope, const double adxMin07,
                 const double adx1, const double pdi1, const double mdi1, string &failWhy)
{
   failWhy = "";
   if(nb < minBars)                              { failWhy = "NB"; return false; }
   if(atr1 <= 0.0)                               { failWhy = "WARMUP"; return false; }
   if(A < minRange * atr1 - TP37_EPS)            failWhy = "RANGE";
   if(failWhy == "" && er < minER - TP37_EPS)    failWhy = "ER";
   if(failWhy == "" && (A / atr1) / (double)nb < minSlope - TP37_EPS) failWhy = "SLOPE07";
   if(failWhy == "" && adxMin07 > 0.0)
   {
      if(adx1 == EMPTY_VALUE || pdi1 == EMPTY_VALUE || mdi1 == EMPTY_VALUE) failWhy = "WARMUP";
      else if(adx1 < adxMin07 - TP37_EPS) failWhy = "ADX";
      else if(pdi1 - mdi1 <= TP37_EPS) failWhy = "DI";
   }
   return (failWhy == "");
}

// 07b 判定核心（阈值来自 cfg；自测可传入不同阈值）
bool Gate07BCore(const SInd &I, const int li, const int ei, const int kb, const SScanCfg &cfg, SGate &out)
{
   Gate_Clear(out);
   int g = (cfg.gateAt == 0) ? ei : kb;         // 默认在波段高点那根 Ei 判定
   out.g = g;
   int nb = ei - li;
   if(nb < cfg.minBars) { out.failWhy = "NB"; return false; }
   if(g < 0 || g >= I.n || ei < 0 || ei >= I.n || li < 0) { out.failWhy = "WARMUP"; return false; }
   // 判定时点早于预热：失败（不得改用 bar1 代替）
   if(I.adx[g] == EMPTY_VALUE || I.slope[g] == EMPTY_VALUE || I.pdi[g] == EMPTY_VALUE || I.mdi[g] == EMPTY_VALUE)
   {
      out.failWhy = "WARMUP";
      return false;
   }
   if(I.atr[ei] == EMPTY_VALUE || I.atr[ei] <= 0.0) { out.failWhy = "WARMUP"; return false; }   // 不得除零
   if(cfg.erWin > 0 && g - cfg.erWin < 0) { out.failWhy = "WARMUP"; return false; }
   double A = I.h[ei] - I.l[li];
   out.adx = I.adx[g];
   out.pdi = I.pdi[g];
   out.mdi = I.mdi[g];
   out.atrEi = I.atr[ei];
   out.mult = A / out.atrEi;                    // 用波段高点那根的 ATR14，与判定时点 g 无关
   out.er = (cfg.erWin == 0) ? Ind_ERLeg(I, li, ei) : Ind_ERWin(I, g, cfg.erWin);
   out.slope = I.slope[g];
   string why = "";
   out.pass = Gate07B_Eval(nb, out.adx, out.pdi, out.mdi, out.mult, out.er, out.slope, cfg.minBars,
                           cfg.adxMin, cfg.multMin, cfg.erMin, cfg.slopeMin, why);
   out.failWhy = why;
   return out.pass;
}

// 07 判定核心：判定时点是 bar1（kb），用 ATR14[1]；ADX/ATR 仍是自写实现
bool Gate07Core(const SInd &I, const int li, const int ei, const int kb, const SScanCfg &cfg, SGate &out)
{
   Gate_Clear(out);
   out.g = kb;
   int nb = ei - li;
   if(nb < cfg.minBars) { out.failWhy = "NB"; return false; }
   if(kb < 0 || kb >= I.n || ei < 0 || li < 0 || I.atr[kb] == EMPTY_VALUE || I.atr[kb] <= 0.0) { out.failWhy = "WARMUP"; return false; }
   double A = I.h[ei] - I.l[li];
   out.adx = I.adx[kb];
   out.pdi = I.pdi[kb];
   out.mdi = I.mdi[kb];
   out.atrEi = (I.atr[ei] != EMPTY_VALUE) ? I.atr[ei] : 0.0;
   out.mult = A / I.atr[kb];                    // 07：强度 = A / ATR14[1]
   out.er = Ind_ERLeg(I, li, ei);
   out.slope = out.mult / (double)nb;           // 07 的叶子斜率
   string why = "";
   out.pass = Gate07_Eval(A, I.atr[kb], nb, out.er, cfg.minBars, cfg.r07MinRange, cfg.r07MinER, cfg.r07MinSlope,
                          cfg.r07ADXMin, out.adx, out.pdi, out.mdi, why);
   out.failWhy = why;
   return out.pass;
}

bool Gate07B(const SInd &I, const int li, const int ei, const int kb, SGate &out)
{
   return Gate07BCore(I, li, ei, kb, g_cfg, out);
}

bool Gate07(const SInd &I, const int li, const int ei, const int kb, SGate &out)
{
   return Gate07Core(I, li, ei, kb, g_cfg, out);
}

// 回调中是否撤单（纯函数，第 3.3.5 节）。已有成交时一律不撤
bool Gate_RecheckCancelPure(const int mode, const double pdi, const double mdi, const double adx, const double slope,
                            const double adxMin, const bool hasFill)
{
   if(hasFill) return false;
   if(mode <= 0) return false;
   if(pdi - mdi <= TP37_EPS) return true;                          // DI 方向反转
   if(mode >= 2)
   {
      if(adx < adxMin - 5.0 - TP37_EPS) return true;
      if(slope < 0.0) return true;
   }
   return false;
}

// 用 bar1（kb）的指标值判断是否撤单；I 为该波段方向的坐标系。仅 07B 模式生效（InpGateRecheck 属于 07b 参数）
bool Gate_RecheckCancel(const SInd &I, const int kb)
{
   if(g_cfg.stratMode != (int)STRAT_07B) return false;
   if(g_cfg.recheck <= 0) return false;
   if(kb < 0 || kb >= I.n) return false;
   if(I.pdi[kb] == EMPTY_VALUE || I.mdi[kb] == EMPTY_VALUE) return false;
   double adx = (I.adx[kb] != EMPTY_VALUE) ? I.adx[kb] : 100.0;
   double slope = (I.slope[kb] != EMPTY_VALUE) ? I.slope[kb] : 0.0;
   return Gate_RecheckCancelPure(g_cfg.recheck, I.pdi[kb], I.mdi[kb], adx, slope, g_cfg.adxMin, g_wave.filledCount > 0);
}

//+------------------------------------------------------------------+
//| TrendScanner（三）：自动参数（第 1.5 节表）                      |
//+------------------------------------------------------------------+
int Scan_EffNPure(const int mode, const ENUM_TIMEFRAMES tf, const int inpN)
{
   if(inpN > 0) return inpN;                    // 手动值同时作用于两种模式
   if(mode == (int)STRAT_07B)
   {
      if(tf == PERIOD_M15) return 16;
      return 12;                                // H1 / H4
   }
   if(tf == PERIOD_M15) return 96;
   if(tf == PERIOD_H4) return 30;
   return 48;
}

int Scan_EffLookbackPure(const int mode, const ENUM_TIMEFRAMES tf, const int inpLookback, const int effN)
{
   if(inpLookback > 0) return inpLookback;
   int v = 1000;
   if(mode == (int)STRAT_07B)
   {
      if(tf == PERIOD_M15) v = 2000;
      else if(tf == PERIOD_H4) v = 600;
      int need = TP37_WARMUP_BARS_07B + 4 * effN;
      if(v < need) v = need;
      return v;
   }
   if(tf == PERIOD_M15) v = 2000;
   else if(tf == PERIOD_H4) v = 500;
   if(v < 4 * effN) v = 4 * effN;
   return v;
}

int Scan_EffMaxWaitPure(const int mode, const ENUM_TIMEFRAMES tf, const int inpWait, const int effN)
{
   if(inpWait > 0) return inpWait;
   if(mode == (int)STRAT_07B) return effN;      // 07b：= N
   if(tf == PERIOD_M15) return 96;
   if(tf == PERIOD_H4) return 12;
   return 24;
}

int Scan_EffN()        { return Scan_EffNPure((int)InpStratMode, InpTimeframe, InpSwingLookbackN); }
int Scan_EffLookback() { return Scan_EffLookbackPure((int)InpStratMode, InpTimeframe, InpLookbackBars, Scan_EffN()); }
int Scan_EffMaxWait()  { return Scan_EffMaxWaitPure((int)InpStratMode, InpTimeframe, InpMaxWaitBars, Scan_EffN()); }

// 07b 回看长度校验：必须 ≥ 300 + 4N（防止指标没收敛）
bool Val_Lookback07B(const int effLookback, const int effN)
{
   return (effLookback >= TP37_WARMUP_BARS_07B + 4 * effN);
}

//+------------------------------------------------------------------+
//| TrendScanner（四）：波段端点（坐标系内的 Li / Ei）               |
//| 三个函数都返回拐点个数（2=找到一条腿，0=没有），                 |
//| lowPv=腿起点 Li，highPv=腿终点 Ei；shift 相对 bar1：shift=kb−k+1 |
//+------------------------------------------------------------------+
void Scan_SetPivot(const SInd &I, const int kb, const int k, const bool isHigh, SPivot &pv)
{
   pv.time = I.t[k];
   pv.price = isHigh ? I.h[k] : I.l[k];
   pv.shift = kb - k + 1;
}

// 从 Li 之后找最高点 Ei（并列取最近）；找不到或 A<=0 返回 false
bool Scan_HighAfter(const SInd &I, const int kb, const int li, int &ei)
{
   ei = -1;
   if(li < 0 || li >= kb) return false;
   ei = li + 1;
   for(int k = li + 1; k <= kb; k++)
   {
      if(I.h[k] >= I.h[ei]) ei = k;
   }
   return (I.h[ei] - I.l[li] > 0.0);
}

// 默认：N 根窗口高低点（第 3.3.6 节）。Li=窗口内 l' 最低（并列取最近）；Li==kb → 无波段
int Scan_PivotsNBar(const SInd &I, const int kb, const int N, SPivot &lowPv, SPivot &highPv)
{
   if(kb < 1 || kb >= I.n || N < 2) return 0;
   int st = kb - N + 1;
   if(st < 0) st = 0;
   int li = st;
   for(int k = st; k <= kb; k++)
   {
      if(I.l[k] <= I.l[li]) li = k;
   }
   if(li == kb) return 0;                       // 最低点就是刚收盘这根
   int ei = -1;
   if(!Scan_HighAfter(I, kb, li, ei)) return 0;
   Scan_SetPivot(I, kb, li, false, lowPv);
   Scan_SetPivot(I, kb, ei, true, highPv);
   return 2;
}

// 备选（仅研究）：分形。Li=最近一个已确认的分形低点（左右各 fb 根更高，右侧 fb 根必须已收盘），
// 且其后没有更低的低点；Ei=其后最高点。搜索范围：最近 4N 根
int Scan_PivotsFractal(const SInd &I, const int kb, const int N, const int fb, SPivot &lowPv, SPivot &highPv)
{
   if(kb < 2 * fb || kb >= I.n || fb < 1) return 0;
   int lo = kb - 4 * N;
   if(lo < fb) lo = fb;
   int li = -1;
   for(int k = kb - fb; k >= lo; k--)
   {
      bool isFr = true;
      for(int j = 1; j <= fb; j++)
      {
         if(I.l[k - j] <= I.l[k] || I.l[k + j] <= I.l[k]) { isFr = false; break; }
      }
      if(isFr) { li = k; break; }
   }
   if(li < 0) return 0;
   for(int m = li + 1; m <= kb; m++)
   {
      if(I.l[m] <= I.l[li]) return 0;           // 起点已被跌破
   }
   int ei = -1;
   if(!Scan_HighAfter(I, kb, li, ei)) return 0;
   Scan_SetPivot(I, kb, li, false, lowPv);
   Scan_SetPivot(I, kb, ei, true, highPv);
   return 2;
}

// 备选（仅研究）：ATR 阈值 ZigZag，只输出已确认拐点。Li=最近一个已确认的低拐点，Ei=其后最高点
int Scan_PivotsZigZag(const SInd &I, const int kb, const int N, const double mult, SPivot &lowPv, SPivot &highPv)
{
   if(kb < 2 || kb >= I.n || mult <= 0.0) return 0;
   int st = kb - 4 * N;
   if(st < 0) st = 0;
   int trend = 0;                               // 0=未知 +1=上行腿 -1=下行腿
   int hi = st, lo = st, lastLow = -1;
   for(int k = st + 1; k <= kb; k++)
   {
      if(I.atr[k] == EMPTY_VALUE) { hi = k; lo = k; continue; }
      double thr = mult * I.atr[k];
      if(trend == 0)
      {
         if(I.h[k] > I.h[hi]) hi = k;
         if(I.l[k] < I.l[lo]) lo = k;
         if(lo < k && I.h[k] - I.l[lo] >= thr)      { trend = 1; lastLow = lo; hi = k; }
         else if(hi < k && I.h[hi] - I.l[k] >= thr) { trend = -1; lo = k; }
      }
      else if(trend > 0)
      {
         if(I.h[k] > I.h[hi]) hi = k;
         else if(I.h[hi] - I.l[k] >= thr) { trend = -1; lo = k; }        // 高拐点确认
      }
      else
      {
         if(I.l[k] < I.l[lo]) lo = k;
         else if(I.h[k] - I.l[lo] >= thr) { trend = 1; lastLow = lo; hi = k; }   // 低拐点确认
      }
   }
   if(lastLow < 0 || lastLow >= kb) return 0;
   for(int m = lastLow + 1; m <= kb; m++)
   {
      if(I.l[m] <= I.l[lastLow]) return 0;      // 起点已被跌破
   }
   int ei = -1;
   if(!Scan_HighAfter(I, kb, lastLow, ei)) return 0;
   Scan_SetPivot(I, kb, lastLow, false, lowPv);
   Scan_SetPivot(I, kb, ei, true, highPv);
   return 2;
}

//+------------------------------------------------------------------+
//| SwingTracker：几何、冻结、已用高点 / 已耗尽低点                  |
//+------------------------------------------------------------------+
// 纯函数：由 L,H 算 E1,S,D（多头：E1=H−入场%×A；空头：E1=L+入场%×A）。
// SL_ATR 且止损比允许的回调百分比更深时返回 false（END_SL_TOO_FAR）
bool Wave_GeomPure(const int dir, const double L, const double H, const double entryPct, const double stopPct,
                   const int slVariant, const double slDistATR, const double slMaxRetPct, const double atr1,
                   const double bufUSD, double &E1, double &S, double &D, double &depthPct)
{
   double A = H - L;
   E1 = 0.0;
   S = 0.0;
   D = 0.0;
   depthPct = stopPct;
   if(A <= 0.0) return false;
   double extreme = (dir > 0) ? H : L;                              // 波段终点
   E1 = extreme - (double)dir * entryPct / 100.0 * A;
   if(slVariant == (int)SL_FIXED_PCT)
   {
      // 默认：Enoch 的 45%
      S = extreme - (double)dir * stopPct / 100.0 * A - (double)dir * bufUSD;
   }
   else
   {
      // SL_ATR：仅回测/模拟对照
      double d0 = MathMax((stopPct - entryPct) / 100.0 * A, slDistATR * atr1);
      double maxRet = MathMin(slMaxRetPct, TP37_HARD_MAX_SL_RET_PCT);
      depthPct = entryPct + d0 / A * 100.0;
      if(depthPct > maxRet + 1e-9) return false;
      S = E1 - (double)dir * d0 - (double)dir * bufUSD;
   }
   D = MathAbs(E1 - S);
   return true;
}

// 回调百分比：价格相对波段终点回撤了幅度的百分之几
double Wave_RetracePct(const int dir, const double L, const double H, const double price)
{
   double A = H - L;
   if(A <= 0.0) return 0.0;
   if(dir > 0) return (H - price) / A * 100.0;
   return (price - L) / A * 100.0;
}

// 由 L,H,A 与止损变体算 E1,S,D；只在冻结前调用。w.atrAtArm 须已填 ATR14[bar1]
bool Wave_RecomputeCfg(SWave &w, const SScanCfg &cfg)
{
   double e1 = 0.0, s = 0.0, d = 0.0, depth = 0.0;
   w.A = w.H - w.L;
   if(!Wave_GeomPure(w.dir, w.L, w.H, cfg.entryPct, cfg.stopPct, cfg.slVariant, cfg.slDistATR, cfg.slMaxRet,
                     w.atrAtArm, cfg.stopBuf, e1, s, d, depth)) return false;
   w.E1 = Util_NormPrice(e1);
   w.S = Util_NormPrice(s);
   w.D = MathAbs(w.E1 - w.S);
   w.step = cfg.addStep;
   return true;
}

bool Wave_Recompute(SWave &w)
{
   return Wave_RecomputeCfg(w, g_cfg);
}

// ARM 时调用：冻结几何与强度数据。此后任何代码都不得再改 L,H,A,E1,S 与 gate 强度值
// （本文件中这些字段只在 Scan_BuildCore / Wave_Recompute（冻结前）与 Store_LoadAll（恢复）里被赋值）
void Wave_Freeze(SWave &w)
{
   w.valid = true;
   w.entered = false;
   w.entry0Fill = 0.0;
   w.filledCount = 0;
   w.filledVolume = 0.0;
   w.skipMask = 0;
   w.trailActive = false;
   w.trailSL = 0.0;
   w.safeMode = false;
   for(int k = 0; k < TP37_MAX_LEVELS; k++) w.pendingTickets[k] = 0;
}

int Wave_FindUsedEi(const datetime eiTime, const int dir)
{
   int n = ArraySize(g_usedEi);
   for(int i = 0; i < n; i++)
   {
      if(g_usedEi[i] == eiTime && g_usedEiDir[i] == dir) return i;
   }
   return -1;
}

// 该方向的这个高点（空头为低点）是否已用过
bool Wave_HighUsed(const datetime eiTime, const int dir)
{
   return (Wave_FindUsedEi(eiTime, dir) >= 0);
}

void Wave_MarkHighUsed(const datetime eiTime, const int dir)
{
   if(eiTime <= 0) return;
   if(Wave_FindUsedEi(eiTime, dir) >= 0) return;
   int n = ArraySize(g_usedEi);
   if(n >= TP37_USED_MAX)
   {
      for(int i = 1; i < n; i++)
      {
         g_usedEi[i - 1] = g_usedEi[i];
         g_usedEiDir[i - 1] = g_usedEiDir[i];
      }
      n--;
   }
   ArrayResize(g_usedEi, n + 1);
   ArrayResize(g_usedEiDir, n + 1);
   g_usedEi[n] = eiTime;
   g_usedEiDir[n] = dir;
}

// 撤回一个「已用」标记（仅用于：重放得到的虚拟布防在实际挂单时被临时守卫挡住，下一根需重新评估）
void Wave_UnmarkHighUsed(const datetime eiTime, const int dir)
{
   int idx = Wave_FindUsedEi(eiTime, dir);
   if(idx < 0) return;
   int n = ArraySize(g_usedEi);
   for(int i = idx + 1; i < n; i++)
   {
      g_usedEi[i - 1] = g_usedEi[i];
      g_usedEiDir[i - 1] = g_usedEiDir[i];
   }
   ArrayResize(g_usedEi, n - 1);
   ArrayResize(g_usedEiDir, n - 1);
}

int Wave_FindUsedLi(const datetime liTime, const int dir)
{
   int n = ArraySize(g_usedLi);
   for(int i = 0; i < n; i++)
   {
      if(g_usedLi[i] == liTime && g_usedLiDir[i] == dir) return i;
   }
   return -1;
}

// 同一个波段起点已做满 InpMaxPerL 次（或已被标记耗尽）
bool Wave_LowExhausted(const datetime liTime, const int dir)
{
   int idx = Wave_FindUsedLi(liTime, dir);
   if(idx < 0) return false;
   return (g_usedLiCnt[idx] >= InpMaxPerL);
}

// 记录波段起点的使用：full=true 直接耗尽（破 L / 打到 S）；否则次数 +1（该波段成交过一次）
// 假设：「同一低点最多做几次」按「有过成交的波段数」计；只布防未成交就被撤销（创新高/超时）的不计次数
void Wave_MarkLowExhaustedEx(const datetime liTime, const int dir, const bool full)
{
   if(liTime <= 0) return;
   int idx = Wave_FindUsedLi(liTime, dir);
   if(idx < 0)
   {
      int n = ArraySize(g_usedLi);
      if(n >= TP37_USED_MAX)
      {
         for(int i = 1; i < n; i++)
         {
            g_usedLi[i - 1] = g_usedLi[i];
            g_usedLiDir[i - 1] = g_usedLiDir[i];
            g_usedLiCnt[i - 1] = g_usedLiCnt[i];
         }
         n--;
      }
      ArrayResize(g_usedLi, n + 1);
      ArrayResize(g_usedLiDir, n + 1);
      ArrayResize(g_usedLiCnt, n + 1);
      g_usedLi[n] = liTime;
      g_usedLiDir[n] = dir;
      g_usedLiCnt[n] = 0;
      idx = n;
   }
   if(full) g_usedLiCnt[idx] = (InpMaxPerL > g_usedLiCnt[idx] + 1) ? InpMaxPerL : (g_usedLiCnt[idx] + 1);
   else g_usedLiCnt[idx] = g_usedLiCnt[idx] + 1;
}

void Wave_MarkLowExhausted(const datetime liTime, const int dir)
{
   Wave_MarkLowExhaustedEx(liTime, dir, true);
}

//+------------------------------------------------------------------+
//| TrendScanner（五）：由已收盘 K 线生成候选波段                    |
//+------------------------------------------------------------------+
// 由 input 生成扫描阈值快照。模式隔离在这里落实：
//   STRAT_07B 分支只读 InpGate* / InpMaPeriod / InpMaSlopeBars；STRAT_07 分支只读四个 07 旧阈值
void Scan_CfgFromInputs(SScanCfg &cfg)
{
   ZeroMemory(cfg);
   cfg.stratMode = (int)InpStratMode;
   cfg.swingMode = (int)InpSwingMode;
   cfg.N = Scan_EffN();
   cfg.minBars = InpMinBars;
   cfg.fractalBars = InpFractalBars;
   cfg.zzMult = InpZigZagATRMult;
   cfg.pAtr = InpATRPeriod;
   cfg.pAdx = InpADXPeriod;
   if(InpStratMode == STRAT_07B)
   {
      cfg.warmup = TP37_WARMUP_BARS_07B;
      cfg.pMa = InpMaPeriod;
      cfg.sb = InpMaSlopeBars;
      cfg.gateAt = InpGateAt;
      cfg.erWin = InpGateERWin;
      cfg.recheck = InpGateRecheck;
      cfg.adxMin = InpGateADXMin;
      cfg.multMin = InpGateMinMult;
      cfg.erMin = InpGateERMin;
      cfg.slopeMin = InpGateSlopeMin;
   }
   else
   {
      cfg.warmup = cfg.N + InpATRPeriod;
      cfg.r07MinRange = Inp07MinRangeATR;
      cfg.r07MinER = Inp07MinER;
      cfg.r07MinSlope = Inp07MinSlope;
      cfg.r07ADXMin = Inp07ADXMin;
   }
   cfg.pbStartATR = InpPbStartATR;
   cfg.entryPct = InpEntryRetracePct;
   cfg.stopPct = InpStopRetracePct;
   cfg.stopBuf = InpStopBufferUSD;
   cfg.lateMaxPct = InpLateEntryMaxPct;
   cfg.slVariant = (int)InpSlVariant;
   cfg.entryMode = (int)InpEntryMode;
   cfg.slDistATR = InpSlDistATR;
   cfg.slMaxRet = InpSlMaxRetPct;
   cfg.gapMaxATR = InpGapMaxATR;
   cfg.addStep = InpAddStepUSD;
}

// 波动健康检查（第 10.6 节）：ATR/Close 须在 [0.0003, 0.02]（H1）。
// 假设：其它周期按 √(周期秒数/3600) 换算（波动率随时间的平方根放大；文档只写「按时间比例换算」）
bool Scan_VolHealthy(const double atr, const double closePrice)
{
   if(atr <= 0.0 || closePrice == 0.0) return false;
   double f = MathSqrt((double)PeriodSeconds(InpTimeframe) / 3600.0);
   double r = atr / MathAbs(closePrice);
   return (r >= 0.0003 * f && r <= 0.02 * f);
}

// 核心：在坐标系 I（dir>0 用多头坐标，dir<0 用空头坐标）里找腿、做趋势判定、算几何。
// 返回 true 表示得到一个通过趋势判定的候选（尚未检查迟到/回调开始/已用）。whyNot 为未通过原因
bool Scan_BuildCore(const SInd &I, const SScanCfg &cfg, const int dir, SWave &cand, SGate &gate, string &whyNot)
{
   ZeroMemory(cand);
   Gate_Clear(gate);
   whyNot = "";
   int kb = I.n - 1;
   // 预热期不产生信号（07b：绝对序号 < 300；07：< N + ATR 周期）
   if(kb < 1 || I.base + kb < cfg.warmup) { whyNot = "WARMUP"; return false; }
   SPivot lowPv, highPv;
   ZeroMemory(lowPv);
   ZeroMemory(highPv);
   int np = 0;
   if(cfg.swingMode == (int)SWING_FRACTAL)     np = Scan_PivotsFractal(I, kb, cfg.N, cfg.fractalBars, lowPv, highPv);
   else if(cfg.swingMode == (int)SWING_ZIGZAG) np = Scan_PivotsZigZag(I, kb, cfg.N, cfg.zzMult, lowPv, highPv);
   else                                        np = Scan_PivotsNBar(I, kb, cfg.N, lowPv, highPv);
   if(np < 2) { whyNot = "NO_LEG"; return false; }
   int li = kb - lowPv.shift + 1;
   int ei = kb - highPv.shift + 1;
   double A = I.h[ei] - I.l[li];
   if(A <= 0.0) { whyNot = "NO_LEG"; return false; }
   //--- 候选几何：换回原始价格（空头 L,H 取反）
   cand.dir = dir;
   if(dir > 0) { cand.L = I.l[li]; cand.H = I.h[ei]; }
   else        { cand.H = -I.l[li]; cand.L = -I.h[ei]; }
   cand.A = cand.H - cand.L;
   cand.startTime = I.t[li];
   cand.endTime = I.t[ei];
   cand.liShiftAtArm = lowPv.shift;
   cand.eiShiftAtArm = highPv.shift;
   cand.nb = ei - li;
   cand.atrAtArm = (I.atr[kb] != EMPTY_VALUE) ? I.atr[kb] : 0.0;
   cand.atrAtEi = (I.atr[ei] != EMPTY_VALUE) ? I.atr[ei] : 0.0;
   if(cand.atrAtArm <= 0.0) { whyNot = "WARMUP"; return false; }
   //--- 趋势判定：07b 四指标（默认）或 07 大波段规则。两条路径各自只用自己的阈值
   bool ok = false;
   if(cfg.stratMode == (int)STRAT_07B) ok = Gate07BCore(I, li, ei, kb, cfg, gate);
   else                                ok = Gate07Core(I, li, ei, kb, cfg, gate);
   if(!ok)
   {
      whyNot = gate.failWhy;
      if(!g_inReplay && (int)InpLogLevel >= (int)LOG_DEBUG)
         Log_Write(LOG_DEBUG, "GATE_FAIL", Util_DirName(dir) + " Li=" + Util_T(cand.startTime) + " Ei=" + Util_T(cand.endTime) +
                   " 第一个失败项=" + gate.failWhy + " nb=" + Util_I(cand.nb) + " ADX=" + Util_V(gate.adx, 2) + " +DI=" + Util_V(gate.pdi, 2) +
                   " -DI=" + Util_V(gate.mdi, 2) + " A/ATR=" + Util_D(gate.mult, 3) + " ER=" + Util_D(gate.er, 3) + " slope=" + Util_V(gate.slope, 4));
      return false;
   }
   //--- 冻结用的强度数据（g 时刻的值）
   cand.gateG = I.base + gate.g;
   cand.adxG = (gate.adx != EMPTY_VALUE) ? gate.adx : 0.0;
   cand.pdiG = (gate.pdi != EMPTY_VALUE) ? gate.pdi : 0.0;
   cand.mdiG = (gate.mdi != EMPTY_VALUE) ? gate.mdi : 0.0;
   cand.strengthATR = gate.mult;
   if(cfg.stratMode == (int)STRAT_07B)
   {
      cand.slopeG = gate.slope;
      cand.erG = gate.er;
      cand.multEi = gate.mult;
   }
   else
   {
      cand.er07 = gate.er;
      cand.slope07 = gate.slope;
      cand.erG = gate.er;
      cand.multEi = (cand.atrAtEi > 0.0) ? (A / cand.atrAtEi) : 0.0;
   }
   //--- 数据缺口守卫：腿起点之后任一根的开盘相对上一根收盘的缺口 > InpGapMaxATR×ATR14 → 该波段作废
   if(cfg.gapMaxATR > 0.0)
   {
      for(int k = li + 1; k <= kb; k++)
      {
         if(I.atr[k - 1] == EMPTY_VALUE) continue;
         if(MathAbs(I.o[k] - I.c[k - 1]) > cfg.gapMaxATR * I.atr[k - 1]) { whyNot = "DATA_GAP"; return false; }
      }
   }
   //--- 几何：E1, S, D（SL_ATR 过深 → END_SL_TOO_FAR）
   if(!Wave_RecomputeCfg(cand, cfg)) { whyNot = "SL_TOO_FAR"; return false; }
   return true;
}

// 文档签名：内部取 g_ind[dir>0 ? 0 : 1]
bool Scan_BuildFromClosedBars(const int dir, SWave &cand, string &whyNot)
{
   SGate gate;
   Gate_Clear(gate);
   if(dir > 0) return Scan_BuildCore(g_ind[0], g_cfg, dir, cand, gate, whyNot);
   return Scan_BuildCore(g_ind[1], g_cfg, dir, cand, gate, whyNot);
}

// 迟到：rates 按时间序列（下标 1 = 最近已收盘）。限价模式 Close[1] 已到或穿过 E1 即迟到；
// 市价对照模式：回调百分比超过 InpLateEntryMaxPct 才算迟到
bool Scan_IsLate(const SWave &w, const MqlRates &rates[])
{
   if(ArraySize(rates) < 2) return true;
   double c1 = rates[1].close;
   if(g_cfg.entryMode == (int)ENTRY_MARKET)
      return (Wave_RetracePct(w.dir, w.L, w.H, c1) > g_cfg.lateMaxPct + 1e-9);
   if(w.dir > 0) return (c1 <= w.E1);
   return (c1 >= w.E1);
}

// 评估核心：多空各跑一遍（坐标不同、代码相同），同时合格取 A/ATR 较大者（相等取 Ei 更新者），再被方向过滤。
// 返回 1=可布防（cand 已填）；0=本根不布防（不记已用）；2=迟到或止损过深（已把 Ei 记为已用）
int Scan_EvaluateCore(const SInd &IL, const SInd &IS, const SScanCfg &cfg, const int dirMode, SWave &cand, string &why)
{
   SWave cu, cd;
   SGate gu, gd;
   ZeroMemory(cu);
   ZeroMemory(cd);
   Gate_Clear(gu);
   Gate_Clear(gd);
   string wu = "", wd = "";
   bool okU = Scan_BuildCore(IL, cfg, 1, cu, gu, wu);
   bool okD = Scan_BuildCore(IS, cfg, -1, cd, gd, wd);
   //--- 止损过深（SL_ATR）：放弃该波段并把 Ei 记已用
   if(!okU && wu == "SL_TOO_FAR" && !Wave_HighUsed(cu.endTime, 1))
   {
      Wave_MarkHighUsed(cu.endTime, 1);
      if(!g_inReplay) Log_Write(LOG_INFO, "WAVE_END", "END_SL_TOO_FAR UP A=" + Util_P(cu.A) + " ATR=" + Util_P(cu.atrAtArm) + " Ei=" + Util_T(cu.endTime));
   }
   if(!okD && wd == "SL_TOO_FAR" && !Wave_HighUsed(cd.endTime, -1))
   {
      Wave_MarkHighUsed(cd.endTime, -1);
      if(!g_inReplay) Log_Write(LOG_INFO, "WAVE_END", "END_SL_TOO_FAR DOWN A=" + Util_P(cd.A) + " ATR=" + Util_P(cd.atrAtArm) + " Ei=" + Util_T(cd.endTime));
   }
   if(!okU && !okD) { why = wu + "/" + wd; return 0; }
   bool pickUp = okU;
   if(okU && okD)
   {
      if(cd.strengthATR > cu.strengthATR + TP37_EPS) pickUp = false;
      else if(MathAbs(cd.strengthATR - cu.strengthATR) <= TP37_EPS && cd.endTime > cu.endTime) pickUp = false;
   }
   if(pickUp) cand = cu;
   else       cand = cd;
   //--- 方向过滤
   if((dirMode == (int)DIR_LONG_ONLY && cand.dir < 0) || (dirMode == (int)DIR_SHORT_ONLY && cand.dir > 0)) { why = "DIR"; return 0; }
   //--- 一个高点只用一次；同一起点最多 InpMaxPerL 次
   if(Wave_HighUsed(cand.endTime, cand.dir)) { why = "EI_USED"; return 0; }
   if(Wave_LowExhausted(cand.startTime, cand.dir)) { why = "LI_EXHAUSTED"; return 0; }
   //--- 迟到：放弃并把该 Ei 记已用，不追价
   int kb = IL.n - 1;
   double close1 = IL.c[kb];                    // 多头坐标 = 原始收盘价
   MqlRates rr[];
   ArrayResize(rr, 2);
   ZeroMemory(rr[0]);
   ZeroMemory(rr[1]);
   rr[1].close = close1;
   rr[1].time = IL.t[kb];
   if(Scan_IsLate(cand, rr))
   {
      Wave_MarkHighUsed(cand.endTime, cand.dir);
      why = "LATE";
      if(!g_inReplay) Log_Write(LOG_INFO, "WAVE_END", "END_LATE 迟到不追价 " + Util_DirName(cand.dir) + " Close[1]=" + Util_P(close1) + " E1=" + Util_P(cand.E1) +
                                " L=" + Util_P(cand.L) + " H=" + Util_P(cand.H) + " Ei=" + Util_T(cand.endTime));
      return 2;
   }
   //--- 回调开始：收盘价已从终点回落至少 InpPbStartATR×ATR14[1]；未回落则本根不布防、不记已用
   double pb = cfg.pbStartATR * cand.atrAtArm;
   if(cand.dir > 0 && close1 > cand.H - pb + 1e-12) { why = "NO_PULLBACK"; return 0; }
   if(cand.dir < 0 && close1 < cand.L + pb - 1e-12) { why = "NO_PULLBACK"; return 0; }
   //--- 波动健康检查
   if(!Scan_VolHealthy(cand.atrAtArm, close1)) { why = "VOL_HEALTH"; return 0; }
   why = "";
   return 1;
}

int Scan_Evaluate(SWave &cand, string &why)
{
   return Scan_EvaluateCore(g_ind[0], g_ind[1], g_cfg, (int)InpDirMode, cand, why);
}

//+------------------------------------------------------------------+
//| PositionSizer：先算最坏，再反推手数（第 8.4 节，M3/M4/G2/G3/G7） |
//+------------------------------------------------------------------+
double Size_Contract()
{
   return SymbolInfoDouble(_Symbol, SYMBOL_TRADE_CONTRACT_SIZE);    // 禁止硬编码 100
}

// 纯函数：向下取整到手数步长；小于最小手数返回 0（绝不上夹到最小手数）
double Size_NormalizeDownPure(const double lots, const double volStep, const double volMin)
{
   if(volStep <= 0.0 || lots <= 0.0) return 0.0;
   double v = MathFloor(lots / volStep + 1e-9) * volStep;
   v = NormalizeDouble(v, 8);
   if(v < volMin - 1e-12) return 0.0;
   return v;
}

double Size_NormalizeDown(const double lots)
{
   return Size_NormalizeDownPure(lots, g_volStep, g_volMin);
}

// 纯函数：n_max = floor((D − minGap)/step)
int Size_NMaxPure(const double D, const double minGap, const double step)
{
   if(step <= 0.0) return 0;
   int n = (int)MathFloor((D - minGap) / step + 1e-9);
   if(n < 0) n = 0;
   return n;
}

// 最后一张加仓价离止损至少 InpMinAddToStopUSD，且不小于经纪商最小止损距离
int Size_NMax(const SWave &w)
{
   double minGap = MathMax(InpMinAddToStopUSD * g_pointPerUsd, Util_StopsDist());
   return Size_NMaxPure(w.D, minGap, w.step * g_pointPerUsd);
}

// 纯函数：每 1 盎司的最坏亏损（美元）= 各价位到 S 的距离之和 + 每张单的点差/滑点/跳空缓冲(/佣金)
double Size_LossUnitPure(const int dir, const double E1, const double S, const double step, const int n, const double atr,
                         const double e0Override, const bool stress, const double spreadUSD, const double slipUSD,
                         const double gapBufATR, const double commUSD, const double stressGapATR)
{
   double e0 = (e0Override > 0.0) ? e0Override : E1;
   int cnt = n + 1;
   double structural = 0.0;
   for(int k = 0; k <= n; k++)
   {
      double ek = e0 - (double)dir * (double)k * step;
      structural += MathAbs(ek - S);
   }
   double extra = 0.0;
   if(stress) extra = (double)cnt * (spreadUSD + slipUSD + stressGapATR * atr);
   else       extra = (double)cnt * (spreadUSD + slipUSD + gapBufATR * atr + commUSD);
   return structural + extra;
}

double Size_LossUnit(const SWave &w, const int n, const double atr, const double e0Override, const bool stress)
{
   return Size_LossUnitPure(w.dir, w.E1, w.S, w.step, n, atr, e0Override, stress, InpRiskSpreadUSD, InpRiskSlipUSD,
                            InpRiskGapBufATR, InpRiskCommUSD, InpStressGapATR);
}

// 纯函数：成本守卫 D_min = MAX(美元下限, 成本/比例, 价格百分比×Close[1], 2×STOPS_LEVEL)。which 返回约束项
double Cost_DMinPure(const double minD, const double spreadNow, const double slip, const double comm, const double maxCostToD,
                     const double pct, const double close1, const double stopsUsd, double &estCost, double &dCost,
                     double &dPct, double &dStops, string &which)
{
   estCost = spreadNow + slip + comm;
   dCost = (maxCostToD > 0.0) ? (estCost / maxCostToD) : 0.0;
   dPct = pct / 100.0 * close1;
   dStops = 2.0 * stopsUsd;
   double d = minD;
   which = "美元下限";
   if(dCost > d)  { d = dCost;  which = "成本比例"; }
   if(dPct > d)   { d = dPct;   which = "价格百分比"; }
   if(dStops > d) { d = dStops; which = "STOPS_LEVEL"; }
   return d;
}

// 纯函数：D 是否通过成本守卫（1e-9 容差：A=150 → D=0.08×150 可能算成 11.9999999）
bool Cost_PassPure(const double D, const double dMin)
{
   return !(D + 1e-9 < dMin);
}

// 成本守卫（07b 规格 5.1；美元/盎司）。布防时用实时点差；重放（虚拟布防）没有历史点差，用预算点差 InpRiskSpreadUSD 代替
double Cost_DMin(string &detail)
{
   double spreadNow = g_inReplay ? InpRiskSpreadUSD : Util_SpreadUSD();
   double stopsUsd = Util_StopsDist() / g_pointPerUsd;
   double close1 = (g_ind[0].n > 0) ? g_ind[0].c[g_ind[0].n - 1] : 0.0;
   double est = 0.0, dCost = 0.0, dPct = 0.0, dStops = 0.0;
   string which = "";
   double d = Cost_DMinPure(InpMinD_USD, spreadNow, InpRiskSlipUSD, InpRiskCommUSD, InpCostMaxCostToD, InpCostMinStopPct,
                            close1, stopsUsd, est, dCost, dPct, dStops, which);
   detail = "D_min=" + Util_D(d, 2) + " [美元下限=" + Util_D(InpMinD_USD, 2) + " 成本比例=" + Util_D(dCost, 2) + " 价格百分比=" + Util_D(dPct, 2) +
            " 2×STOPS_LEVEL=" + Util_D(dStops, 2) + "] est_cost=" + Util_D(est, 2) + " 约束项=" + which;
   return d;
}

// 纯函数：从 nStart 往下找第一个可接受的 (n, lots)。capPriority=0 优先保留加仓次数、缩手数；
// capPriority=1 且有档位/固定手数时优先保留档位手数、减加仓次数（找不到再退回方式 0）
bool Size_ComputePure(const int dir, const double E1, const double S, const double step, const double atr, const double eq,
                      const int lotMode, const double lotPerEquity, const double fixedLot, const double maxLot,
                      const double capMoney, const double stressMoney, const int nStart, const int capPriority,
                      const double spreadUSD, const double slipUSD, const double gapBufATR, const double commUSD,
                      const double stressGapATR, const double contract, const double volStep, const double volMin,
                      const double volMax, int &nOut, double &lotOut, double &budget, double &stress, double &lotsEq,
                      double &lotsCap, double &lotsStress, string &why)
{
   nOut = 0;
   lotOut = 0.0;
   budget = 0.0;
   stress = 0.0;
   lotsEq = 0.0;
   lotsCap = 0.0;
   lotsStress = 0.0;
   why = "";
   if(contract <= 0.0 || eq <= 0.0) { why = "合约大小或净值无效"; return false; }
   bool useEq = false;
   if(fixedLot > 0.0) { lotsEq = fixedLot; useEq = true; }
   else if(lotMode == (int)LOT_EQUITY_STEP)
   {
      if(eq < lotPerEquity) { why = "净值低于档位,放弃,不夹最小手数"; return false; }
      lotsEq = 0.01 * MathFloor(eq / lotPerEquity);
      useEq = true;
   }
   double lotsEqN = Size_NormalizeDownPure(lotsEq, volStep, volMin);
   int pass = (capPriority == 1 && useEq) ? 1 : 0;
   for(; pass >= 0; pass--)
   {
      for(int n = nStart; n >= 0; n--)
      {
         double lu  = Size_LossUnitPure(dir, E1, S, step, n, atr, 0.0, false, spreadUSD, slipUSD, gapBufATR, commUSD, stressGapATR);
         double lus = Size_LossUnitPure(dir, E1, S, step, n, atr, 0.0, true, spreadUSD, slipUSD, gapBufATR, commUSD, stressGapATR);
         if(lu <= 0.0 || lus <= 0.0) continue;
         double lc = Size_NormalizeDownPure(capMoney / (contract * lu), volStep, volMin);
         double ls = Size_NormalizeDownPure(stressMoney / (contract * lus), volStep, volMin);
         double lots = lc;
         if(ls < lots) lots = ls;
         if(useEq && lotsEqN < lots) lots = lotsEqN;               // 冲突取更小者
         if(maxLot < lots) lots = maxLot;
         if(volMax > 0.0 && volMax < lots) lots = volMax;
         lots = Size_NormalizeDownPure(lots, volStep, volMin);
         if(lots < volMin || lots <= 0.0) continue;
         if(pass == 1 && lots + 1e-9 < lotsEqN) continue;           // 方式 1：这一档保不住档位手数，减加仓次数再试
         nOut = n;
         lotOut = lots;
         budget = lots * contract * lu;
         stress = lots * contract * lus;
         lotsCap = lc;
         lotsStress = ls;
         return true;
      }
   }
   why = "最小手数仍超预算";
   return false;
}

// 整组保证金：对 N×lots 做 OrderCalcMargin，预计保证金比例低于 InpMinMarginLevelPct 则不通过；0=不检查
bool Guard_MarginOK(const int dir, const double lots, const double price, const int count)
{
   if(InpMinMarginLevelPct <= 0.0) return true;
   double need = 0.0;
   ENUM_ORDER_TYPE ot = (dir > 0) ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
   if(!OrderCalcMargin(ot, _Symbol, lots * (double)count, price, need)) return false;
   double used = AccountInfoDouble(ACCOUNT_MARGIN) + need;
   if(used <= 0.0) return true;
   double level = AccountInfoDouble(ACCOUNT_EQUITY) / used * 100.0;
   return (level >= InpMinMarginLevelPct);
}

// 先过成本守卫，再按「全部成交且全部打到 S」的最坏亏损反推手数（封顶、压力、档位三者取最小）
bool Size_Compute(SWave &w, int &nOut, double &lotOut, string &why)
{
   nOut = 0;
   lotOut = 0.0;
   why = "";
   string detail = "";
   double dMin = Cost_DMin(detail);
   g_lastDMin = dMin;
   g_lastDMinDetail = detail;
   if(!Cost_PassPure(w.D / g_pointPerUsd, dMin))
   {
      why = "COST_GUARD";
      if(!g_inReplay && Log_Once("COST_GUARD|" + Util_I((long)w.endTime) + "|" + Util_I(w.dir)))
         Log_Write(LOG_INFO, "COST_GUARD", "D=" + Util_D(w.D, 2) + " < " + detail + " 守卫档位=" + Util_D(InpMinD_USD, 2) + "/" + Util_D(InpCostMaxCostToD, 2) +
                   "/" + Util_D(InpCostMinStopPct, 2) + " " + Util_DirName(w.dir) + " A=" + Util_P(w.A) + " Ei=" + Util_T(w.endTime));
      return false;
   }
   if(InpStopBufferUSD > 0.1 * w.D / g_pointPerUsd) { why = "缓冲超过0.1D"; return false; }
   //--- 计划加仓次数：默认变体 B = 0；变体 A 受 n_max、InpMaxAdds 与两个硬上限共同约束
   int nAllow = 0;
   if(InpAddOnEnabled)
   {
      nAllow = Size_NMax(w);
      if(nAllow > InpMaxAdds) nAllow = InpMaxAdds;
      if(nAllow > TP37_HARD_MAX_ADDS) nAllow = TP37_HARD_MAX_ADDS;
      if(nAllow > InpMaxOpenPositions - 1) nAllow = InpMaxOpenPositions - 1;
      if(nAllow > TP37_HARD_MAX_OPEN_POSITIONS - 1) nAllow = TP37_HARD_MAX_OPEN_POSITIONS - 1;
      if(nAllow < 0) nAllow = 0;
   }
   if(g_inReplay) { nOut = nAllow; lotOut = 0.0; return true; }     // 重放只需要几何与张数，不算手数
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double capPct = MathMin(InpMaxWaveRiskPct, TP37_HARD_MAX_WAVE_RISK_PCT);
   double capMoney = eq * capPct / 100.0;
   // 仅策略测试器可临时关封顶（对照用）；非测试器路径永远走封顶
   if(InpTesterDisableRiskCap && MQLInfoInteger(MQL_TESTER) != 0) capMoney = eq;
   double stressMoney = eq * InpStressMaxPct / 100.0;
   int nStart = nAllow;
   while(nStart >= 0)
   {
      int n = 0;
      double lots = 0.0, budget = 0.0, stress = 0.0, le = 0.0, lc = 0.0, ls = 0.0;
      string w2 = "";
      if(!Size_ComputePure(w.dir, w.E1, w.S, w.step, w.atrAtArm, eq, (int)InpLotMode, (double)(int)InpLotPerEquity, InpFixedLot,
                           InpMaxLot, capMoney, stressMoney, nStart, InpCapPriority, InpRiskSpreadUSD, InpRiskSlipUSD,
                           InpRiskGapBufATR, InpRiskCommUSD, InpStressGapATR, g_contract, g_volStep, g_volMin, g_volMax,
                           n, lots, budget, stress, le, lc, ls, w2))
      {
         why = w2;
         return false;
      }
      if(!Guard_MarginOK(w.dir, lots, w.E1, n + 1))
      {
         nStart = n - 1;                        // 保证金不够：减一张再试
         why = "保证金不足";
         continue;
      }
      nOut = n;
      lotOut = lots;
      w.budgetLoss = budget;
      w.stressLoss = stress;
      g_lastLotsEq = le;
      g_lastLotsCap = lc;
      g_lastLotsStress = ls;
      string bind = "封顶";
      if(ls < lc) bind = "压力";
      if(le > 0.0 && le <= lots + 1e-9 && le <= MathMin(lc, ls) + 1e-9) bind = "档位";
      Log_Write(LOG_INFO, "SIZE", "equity=" + Util_D(eq, 2) + " cap=" + Util_D(capMoney, 2) + " lots_eq=" + Util_Lot(le) + " lots_cap=" + Util_Lot(lc) +
                " lots_stress=" + Util_Lot(ls) + " lots=" + Util_Lot(lots) + " n=" + Util_I(n) + " (允许 " + Util_I(nAllow) + ") budget=" + Util_D(budget, 2) +
                " stress=" + Util_D(stress, 2) + " 约束项=" + bind);
      why = "";
      return true;
   }
   if(why == "") why = "最小手数仍超预算或保证金";
   return false;
}

// 第一单成交后强制复核（G4）：已成交按实际价与实际手数，未成交挂单按 E_k 与 w.lot。
// 超预算 → 撤销所有未成交挂单、禁止加仓
void Size_RecheckAfterFill(SWave &w, const double actualE0)
{
   if(w.safeMode) return;
   double per = InpRiskSpreadUSD + InpRiskSlipUSD + InpRiskGapBufATR * w.atrAtArm + InpRiskCommUSD;
   double worst = 0.0;
   bool hasPending = false;
   for(int k = 0; k <= w.nPlanned && k < TP37_MAX_LEVELS; k++)
   {
      double ek = w.E1 - (double)w.dir * (double)k * w.step;
      if(g_lvVol[k] > 0.0)
      {
         double px = (g_lvPrice[k] > 0.0) ? g_lvPrice[k] : ((k == 0 && actualE0 > 0.0) ? actualE0 : ek);
         worst += (MathAbs(px - w.S) + per) * g_lvVol[k] * g_contract;
      }
      else if(g_lvState[k] == LV_PENDING || (g_lvState[k] == LV_NONE && (w.skipMask & (1 << k)) == 0))
      {
         worst += (MathAbs(ek - w.S) + per) * w.lot * g_contract;
         hasPending = true;
      }
   }
   bool over = (worst > w.budgetLoss + 1e-6);
   Log_Write(LOG_INFO, "SIZE_RECHECK", "第一单成交价=" + Util_P(actualE0) + " 计划=" + Util_P(w.E1) + " 按实际成交重算最坏亏损=" + Util_D(worst, 2) +
             " 预算=" + Util_D(w.budgetLoss, 2) + (over ? " 超预算" : " 未超预算"));
   if(over && hasPending)
   {
      Arm_CancelPendings("SIZE_RECHECK over budget");
      for(int j = 0; j <= w.nPlanned && j < TP37_MAX_LEVELS; j++)
      {
         if(g_lvVol[j] <= 0.0 && g_lvState[j] != LV_PENDING)
         {
            g_lvState[j] = LV_SKIPPED;
            w.skipMask |= (1 << j);
         }
      }
      w.nMaxOrders = w.filledCount;
      Log_Write(LOG_INFO, "SIZE_RECHECK", "over budget, adds cancelled：剩余挂单已撤销，禁止加仓");
   }
}

//+------------------------------------------------------------------+
//| NewsCalendar：本地 CSV 事件文件（Common\Files），失败安全        |
//+------------------------------------------------------------------+
int News_TypeFromString(const string s)
{
   string u = s;
   StringTrimLeft(u);
   StringTrimRight(u);
   StringToUpper(u);
   if(u == "NFP") return 0;
   if(u == "CPI") return 1;
   if(u == "FOMC") return 2;
   if(u == "OTHER_HIGH") return 3;
   return -1;
}

int News_BeforeSec(const int type)
{
   if(type == 0) return InpNewsNFPBeforeMin * 60;
   if(type == 1) return InpNewsCPIBeforeMin * 60;
   if(type == 2) return InpNewsFOMCBeforeMin * 60;
   return InpNewsOtherBeforeMin * 60;
}

int News_AfterSec(const int type)
{
   if(type == 0) return InpNewsNFPAfterMin * 60;
   if(type == 1) return InpNewsCPIAfterMin * 60;
   if(type == 2) return InpNewsFOMCAfterMin * 60;
   return InpNewsOtherAfterMin * 60;
}

// 解析手动暂停窗（UTC）："2026.12.11 15:25-15:45;2026.12.17 21:55-22:30"。空串合法（0 个窗）；任何一段非法则整体失败
bool News_ParseManual(const string text, datetime &from[], datetime &to[])
{
   ArrayResize(from, 0);
   ArrayResize(to, 0);
   string all = text;
   StringTrimLeft(all);
   StringTrimRight(all);
   if(StringLen(all) == 0) return true;
   string segs[];
   int ns = StringSplit(all, ';', segs);
   if(ns <= 0) return false;
   int cnt = 0;
   for(int i = 0; i < ns; i++)
   {
      string sg = segs[i];
      StringTrimLeft(sg);
      StringTrimRight(sg);
      if(StringLen(sg) == 0) continue;
      int sp = StringFind(sg, " ");
      if(sp <= 0) return false;
      string ds = StringSubstr(sg, 0, sp);
      string rest = StringSubstr(sg, sp + 1);
      StringTrimLeft(rest);
      string hm[];
      if(StringSplit(rest, '-', hm) != 2) return false;
      datetime day0 = 0;
      int m1 = 0, m2 = 0;
      if(!Util_ParseDate(ds, day0)) return false;
      if(!Util_ParseHHMM(hm[0], m1) || !Util_ParseHHMM(hm[1], m2)) return false;
      if(m2 <= m1) return false;
      ArrayResize(from, cnt + 1);
      ArrayResize(to, cnt + 1);
      from[cnt] = (datetime)(day0 + (long)m1 * 60);
      to[cnt] = (datetime)(day0 + (long)m2 * 60);
      cnt++;
   }
   return true;
}

// 加载事件文件：UTF-8，列 utc_time,event_type,title；utc_time 为 YYYY.MM.DD HH:MM（UTC）。
// 只读 Common 文件夹里的本地 CSV，不联网。文件缺失或任何一行损坏 → 返回 false（失败安全由调用方处理）
bool News_Load()
{
   ArrayResize(g_newsTime, 0);
   ArrayResize(g_newsType, 0);
   g_newsLoaded = false;
   g_newsLastEvent = 0;
   int fh = FileOpen(InpNewsFile, FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ, '\t', CP_UTF8);
   if(fh == INVALID_HANDLE)
   {
      Log_Write(LOG_ERROR, "NEWS", "事件文件打不开: Common\\Files\\" + InpNewsFile + " err=" + Util_I(GetLastError()));
      return false;
   }
   int cnt = 0, bad = 0, lineNo = 0;
   while(!FileIsEnding(fh))
   {
      string line = FileReadString(fh);
      lineNo++;
      StringTrimLeft(line);
      StringTrimRight(line);
      if(StringLen(line) == 0) continue;
      // 跳过 UTF-8 BOM 与表头
      while(StringLen(line) > 0)
      {
         ushort c0 = StringGetCharacter(line, 0);
         if(c0 >= '0' && c0 <= '9') break;
         if((c0 >= 'a' && c0 <= 'z') || (c0 >= 'A' && c0 <= 'Z') || c0 == '#') break;
         line = StringSubstr(line, 1);
      }
      if(StringLen(line) == 0) continue;
      ushort f0 = StringGetCharacter(line, 0);
      if(f0 == '#') continue;
      if(StringFind(line, "utc_time") == 0) continue;
      string cols[];
      int nc = StringSplit(line, ',', cols);
      datetime et = 0;
      int tp = -1;
      if(nc >= 2 && Util_ParseDateTime(cols[0], et)) tp = News_TypeFromString(cols[1]);
      if(nc < 2 || et <= 0 || tp < 0)
      {
         bad++;
         if(bad <= 3) Log_Write(LOG_ERROR, "NEWS", "事件文件第 " + Util_I(lineNo) + " 行无法解析: " + line);
         continue;
      }
      ArrayResize(g_newsTime, cnt + 1, 256);
      ArrayResize(g_newsType, cnt + 1, 256);
      g_newsTime[cnt] = et;
      g_newsType[cnt] = tp;
      cnt++;
   }
   FileClose(fh);
   if(bad > 0 || cnt == 0)
   {
      Log_Write(LOG_ERROR, "NEWS", "事件文件损坏或为空: 有效 " + Util_I(cnt) + " 行, 无法解析 " + Util_I(bad) + " 行");
      ArrayResize(g_newsTime, 0);
      ArrayResize(g_newsType, 0);
      return false;
   }
   // 按时间升序（插入排序；事件数量为千级）
   for(int i = 1; i < cnt; i++)
   {
      datetime kt = g_newsTime[i];
      int ky = g_newsType[i];
      int j = i - 1;
      while(j >= 0 && g_newsTime[j] > kt)
      {
         g_newsTime[j + 1] = g_newsTime[j];
         g_newsType[j + 1] = g_newsType[j];
         j--;
      }
      g_newsTime[j + 1] = kt;
      g_newsType[j + 1] = ky;
   }
   g_newsLastEvent = g_newsTime[cnt - 1];
   g_newsLoaded = true;
   Log_Write(LOG_INFO, "NEWS", "事件文件已加载: " + Util_I(cnt) + " 条, " + Util_T(g_newsTime[0]) + " ~ " + Util_T(g_newsLastEvent) + " (UTC)");
   return true;
}

// 新闻过滤是否生效（关闭仅允许在策略测试器里做对照，OnInit 已校验）
bool News_FilterActive()
{
   if(!InpUseNewsFilter) return false;
   if(InpNewsMode == NEWS_OFF) return false;
   return true;
}

// 日历是否可靠：文件已加载且最后一条事件不早于当前 UTC 日期；否则视为未知数据日
bool News_Reliable(const datetime utc)
{
   if(!News_FilterActive()) return true;
   if(!InpNewsFailSafe) return true;
   if(!g_newsLoaded) return false;
   datetime day0 = (datetime)(utc - (long)utc % 86400);
   return (g_newsLastEvent >= day0);
}

// 第一个时间 >= t 的事件下标（二分）
int News_LowerBound(const datetime t)
{
   int lo = 0, hi = ArraySize(g_newsTime);
   while(lo < hi)
   {
      int mid = (lo + hi) / 2;
      if(g_newsTime[mid] < t) lo = mid + 1;
      else hi = mid;
   }
   return lo;
}

// 当前 UTC 是否处在任一事件窗口 [event−Before, event+After] 或手动窗内
bool News_InWindow(const datetime utc, string &why)
{
   why = "";
   if(!News_FilterActive()) return false;
   int n = ArraySize(g_newsTime);
   if(n > 0)
   {
      int i = News_LowerBound((datetime)(utc - 180 * 60));          // 各类窗口最长 180 分钟
      for(; i < n; i++)
      {
         if(g_newsTime[i] > utc + 180 * 60) break;
         datetime a = (datetime)(g_newsTime[i] - News_BeforeSec(g_newsType[i]));
         datetime b = (datetime)(g_newsTime[i] + News_AfterSec(g_newsType[i]));
         if(utc >= a && utc <= b)
         {
            why = "新闻窗口 " + Util_T(g_newsTime[i]) + " UTC";
            return true;
         }
      }
   }
   int nm = ArraySize(g_manFrom);
   for(int j = 0; j < nm; j++)
   {
      if(utc >= g_manFrom[j] && utc <= g_manTo[j])
      {
         why = "手动暂停窗";
         return true;
      }
   }
   return false;
}

// 距离下一条事件不足 leadSec 秒（或事件刚过 after 窗口内）→ 返回该事件时间；否则 0
datetime News_ImminentEvent(const datetime utc, const int leadSec)
{
   int n = ArraySize(g_newsTime);
   if(n <= 0) return 0;
   int i = News_LowerBound((datetime)(utc - 180 * 60));
   for(; i < n; i++)
   {
      if(g_newsTime[i] > utc + leadSec) break;
      datetime b = (datetime)(g_newsTime[i] + News_AfterSec(g_newsType[i]));
      if(utc >= (datetime)(g_newsTime[i] - leadSec) && utc <= b) return g_newsTime[i];
   }
   return 0;
}

// NEWS_FLATTEN（默认，L1）：重大数据前 InpNewsFlattenLeadMin 分钟整组平仓。只在有持仓时返回 true
bool News_FlattenDue()
{
   if(!News_FilterActive()) return false;
   if(InpNewsPosAction != NEWS_FLATTEN) return false;
   if(g_state != ST_IN_POSITION) return false;
   datetime utc = Tz_ServerToUtc(TimeCurrent());
   return (News_ImminentEvent(utc, InpNewsFlattenLeadMin * 60) > 0);
}

//+------------------------------------------------------------------+
//| RiskGuard：点差（美元）、时段、新闻、熔断                        |
//+------------------------------------------------------------------+
bool Guard_SpreadOK()
{
   return (Util_SpreadUSD() <= InpMaxSpreadUSD + 1e-9);            // 美元，不用 points
}

// 解析 "12.24,12.25,12.31,01.01" → MM*100+DD 列表
bool Guard_ParseBlockDates(const string text, int &dates[])
{
   ArrayResize(dates, 0);
   string all = text;
   StringTrimLeft(all);
   StringTrimRight(all);
   if(StringLen(all) == 0) return true;
   string parts[];
   int np = StringSplit(all, ',', parts);
   int cnt = 0;
   for(int i = 0; i < np; i++)
   {
      string p = parts[i];
      StringTrimLeft(p);
      StringTrimRight(p);
      if(StringLen(p) == 0) continue;
      string md[];
      if(StringSplit(p, '.', md) != 2) return false;
      int mo = 0, dd = 0;
      if(!Util_ParseUInt(md[0], mo) || !Util_ParseUInt(md[1], dd)) return false;
      if(mo < 1 || mo > 12 || dd < 1 || dd > 31) return false;
      ArrayResize(dates, cnt + 1);
      dates[cnt] = mo * 100 + dd;
      cnt++;
   }
   return true;
}

// 时段（纽约本地钟）：不在周末休市、周五禁开、换日窗口、周开盘封锁、节假日名单内
bool Guard_SessionOKAt(const datetime tsrv, string &why)
{
   why = "";
   MqlDateTime ny;
   ZeroMemory(ny);
   Tz_NewYorkParts(tsrv, ny);
   int hhmm = Tz_HHMM(ny);
   int dow = ny.day_of_week;                    // 0=周日 … 5=周五 6=周六
   if(dow == 6 || (dow == 5 && hhmm >= 1700) || (dow == 0 && hhmm < 1700)) { why = "周末休市"; return false; }
   if(dow == 5 && hhmm >= InpFridayNoEntryNY) { why = "周五纽约 " + Util_I(InpFridayNoEntryNY) + " 后禁开"; return false; }
   bool inRoll = false;
   if(InpRolloverStartNY < InpRolloverEndNY) inRoll = (hhmm >= InpRolloverStartNY && hhmm < InpRolloverEndNY);
   else if(InpRolloverStartNY > InpRolloverEndNY) inRoll = (hhmm >= InpRolloverStartNY || hhmm < InpRolloverEndNY);
   if(inRoll) { why = "换日窗口"; return false; }
   if(dow == 0 && hhmm >= 1700 && InpWeekOpenBlockMin > 0)
   {
      int mins = (ny.hour - 17) * 60 + ny.min;
      if(mins < InpWeekOpenBlockMin) { why = "周开盘封锁"; return false; }
   }
   int md = ny.mon * 100 + ny.day;
   int nb = ArraySize(g_blockDates);
   for(int i = 0; i < nb; i++)
   {
      if(g_blockDates[i] == md) { why = "节假日名单"; return false; }
   }
   return true;
}

bool Guard_SessionOK()
{
   string why = "";
   return Guard_SessionOKAt(TimeCurrent(), why);
}

// 新闻：当前 UTC 不在任何事件窗口（文件 ∪ 手动窗）；日历不可靠（缺失/损坏/过期）视为未知数据日
bool Guard_NewsOKAt(const datetime tsrv, string &why)
{
   why = "";
   datetime utc = Tz_ServerToUtc(tsrv);
   if(!News_Reliable(utc)) { why = "新闻日历不可靠（缺失/损坏/过期），视为未知数据日"; return false; }
   if(News_InWindow(utc, why)) return false;
   return true;
}

bool Guard_NewsOK()
{
   string why = "";
   return Guard_NewsOKAt(TimeCurrent(), why);
}

// 过滤窗口（新闻/换日/周五禁开/周开盘）：每分钟（服务器时间）最多重算一次
bool Guard_WindowBlocked(string &why)
{
   datetime now = TimeCurrent();
   datetime slot = (datetime)(now - (long)now % 60);
   if(slot != g_winCheckTime)
   {
      g_winCheckTime = slot;
      string w1 = "";
      g_winBlocked = false;
      g_winWhy = "";
      if(!Guard_SessionOKAt(now, w1)) { g_winBlocked = true; g_winWhy = w1; }
      else if(!Guard_NewsOKAt(now, w1)) { g_winBlocked = true; g_winWhy = w1; }
   }
   why = g_winWhy;
   return g_winBlocked;
}

// 周五纽约 InpFridayFlatNY（默认 15:30）起必须已平仓；周末休市时段同样视为到期
bool Guard_FridayFlatDue()
{
   if(!InpCloseBeforeWeekend) return false;
   MqlDateTime ny;
   ZeroMemory(ny);
   Tz_NewYorkParts(TimeCurrent(), ny);
   int hhmm = Tz_HHMM(ny);
   int dow = ny.day_of_week;
   if(dow == 5 && hhmm >= InpFridayFlatNY) return true;
   if(dow == 6) return true;
   if(dow == 0 && hhmm < 1700) return true;
   return false;
}

// 布防前的全部环境守卫
bool Guard_AllForArm(string &why)
{
   why = "";
   if(!g_tickValid) { why = "无有效报价"; return false; }
   if(!Util_EnvOK()) { why = "终端未连接或不允许自动交易"; return false; }
   if(g_lockLost) { why = "实例锁已丢失"; return false; }
   if(!g_isTester && g_tzState != 1) { why = "时区自检未通过"; return false; }
   if(!Guard_SpreadOK()) { why = "点差过大 " + Util_D(Util_SpreadUSD(), 2) + " > " + Util_D(InpMaxSpreadUSD, 2) + " 美元"; return false; }
   string w1 = "";
   if(Guard_WindowBlocked(w1)) { why = w1; return false; }
   return true;
}

// 自交易日/周开始以来的净值起点倒推（不得在 GV 丢失时用「当前净值」冒充日初）：
// 起点净值 = 当前净值 − 本 EA 自起点以来的已实现盈亏 − 本 EA 当前浮动盈亏；GV 里有本日/本周快照则优先用快照
void Guard_ReconstructDayStart()
{
   datetime now = TimeCurrent();
   int dk = Tz_DayKey(now);
   int wk = Tz_WeekKey(now);
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(g_dayKey != dk || g_dayStartEquity <= 0.0)
   {
      double realized = Hist_RealizedSince(Tz_DayStartSrv(now));
      g_dayStartEquity = eq - realized - fl;
      g_dayKey = dk;
      g_haltedToday = false;
      g_wavesToday = 0;
      g_consecLosses = 0;
      Log_Write(LOG_INFO, "RECOVER", "日初净值按成交历史倒推=" + Util_D(g_dayStartEquity, 2) + " (当前 " + Util_D(eq, 2) + " 已实现 " + Util_D(realized, 2) +
                " 浮动 " + Util_D(fl, 2) + ") dayKey=" + Util_I(dk));
   }
   if(g_weekKey != wk || g_weekStartEquity <= 0.0)
   {
      double realizedW = Hist_RealizedSince(Tz_WeekStartSrv(now));
      g_weekStartEquity = eq - realizedW - fl;
      g_weekKey = wk;
      g_haltedWeek = false;
      Log_Write(LOG_INFO, "RECOVER", "周初净值按成交历史倒推=" + Util_D(g_weekStartEquity, 2) + " weekKey=" + Util_I(wk));
   }
   if(g_peakEquity <= 0.0)
   {
      g_peakEquity = eq;
      if(g_dayStartEquity > g_peakEquity) g_peakEquity = g_dayStartEquity;
      if(g_weekStartEquity > g_peakEquity) g_peakEquity = g_weekStartEquity;
   }
   Store_SaveGuards();
}

// 熔断（M5）：每个 tick 调用。日 1% / 周 2% / 回撤 5% 停开 / 8% 下线；全部标志持久化
void Guard_CircuitCheck()
{
   datetime now = TimeCurrent();
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   if(eq <= 0.0) return;
   bool changed = false;
   //--- 日/周键：每分钟（服务器时间）最多重算一次
   datetime slot = (datetime)(now - (long)now % 60);
   if(slot != g_keyCheckTime)
   {
      g_keyCheckTime = slot;
      int dk = Tz_DayKey(now);
      int wk = Tz_WeekKey(now);
      if(dk != g_dayKey || wk != g_weekKey)
      {
         if(!g_firstTickDone)
         {
            // 启动后第一个 tick 才发现键变了（启动时服务器时间还是旧的）：按成交历史倒推，不用裸当前净值
            Guard_ReconstructDayStart();
         }
         else
         {
            if(dk != g_dayKey)
            {
               g_dayKey = dk;
               g_dayStartEquity = eq;           // 日界第一个 tick 的快照
               if(g_haltedToday) Log_Write(LOG_INFO, "HALT", "新交易日：当日停止标志解除");
               g_haltedToday = false;
               g_wavesToday = 0;
               g_consecLosses = 0;              // 连亏按交易日计，日切换清零
            }
            if(wk != g_weekKey)
            {
               g_weekKey = wk;
               g_weekStartEquity = eq;
               if(g_haltedWeek) Log_Write(LOG_INFO, "HALT", "新的一周：周熔断自动解除（请人工复核上周亏损原因）");
               g_haltedWeek = false;
            }
         }
         changed = true;
      }
   }
   g_firstTickDone = true;
   //--- 峰值
   if(eq > g_peakEquity)
   {
      g_peakEquity = eq;
      if(g_peakEquity - g_peakSaved >= MathMax(0.01, 0.0001 * g_peakEquity)) changed = true;
   }
   //--- 日亏 / 周亏
   if(!g_haltedToday && g_dayStartEquity > 0.0)
   {
      double dayLoss = (g_dayStartEquity - eq) / g_dayStartEquity * 100.0;
      if(dayLoss >= MathMin(InpMaxDailyLossPct, TP37_HARD_MAX_DAILY_LOSS_PCT))
      {
         g_haltedToday = true;
         changed = true;
         Log_Write(LOG_ERROR, "HALT", "日亏熔断: 当日亏损 " + Util_D(dayLoss, 2) + "% >= " + Util_D(InpMaxDailyLossPct, 2) + "% 日初=" + Util_D(g_dayStartEquity, 2) +
                   " 当前=" + Util_D(eq, 2) + "，平掉全部持仓与挂单，当日停止");
         Exit_CloseAll(END_DAILY_LOSS, "daily loss " + Util_D(dayLoss, 2) + "%");
      }
   }
   if(!g_haltedWeek && g_weekStartEquity > 0.0)
   {
      double weekLoss = (g_weekStartEquity - eq) / g_weekStartEquity * 100.0;
      if(weekLoss >= MathMin(InpMaxWeeklyLossPct, TP37_HARD_MAX_WEEKLY_LOSS_PCT))
      {
         g_haltedWeek = true;
         changed = true;
         Log_Write(LOG_ERROR, "HALT", "周亏熔断: 本周亏损 " + Util_D(weekLoss, 2) + "% >= " + Util_D(InpMaxWeeklyLossPct, 2) + "% 周初=" + Util_D(g_weekStartEquity, 2) +
                   "，平仓并停到下周");
         Exit_CloseAll(END_WEEKLY_LOSS, "weekly loss " + Util_D(weekLoss, 2) + "%");
      }
   }
   //--- 回撤：≥ Kill 永久停机；≥ Pause 停开新波段（已有持仓按原 SL/TP 管理，不再加仓）
   if(g_peakEquity > 0.0)
   {
      double dd = (g_peakEquity - eq) / g_peakEquity * 100.0;
      if(!g_killed && dd >= MathMin(InpDrawdownKillPct, TP37_HARD_MAX_DD_KILL_PCT))
      {
         g_killed = true;
         changed = true;
         Log_Write(LOG_ERROR, "HALT", "回撤下线: 自峰值 " + Util_D(g_peakEquity, 2) + " 回撤 " + Util_D(dd, 2) + "% >= " + Util_D(InpDrawdownKillPct, 2) +
                   "%，平掉全部持仓与挂单并永久停机。复位：把 InpResetHaltSwitch 置 true 重新加载一次，再改回 false");
         Exit_CloseAll(END_DRAWDOWN_KILL, "drawdown " + Util_D(dd, 2) + "%");
      }
      else
      {
         bool paused = (dd >= InpDrawdownPausePct);
         if(paused != g_ddPaused)
         {
            g_ddPaused = paused;
            changed = true;
            if(paused) Log_Write(LOG_ERROR, "HALT", "回撤暂停: 自峰值回撤 " + Util_D(dd, 2) + "% >= " + Util_D(InpDrawdownPausePct, 2) + "%，停开新波段、不再加仓，请复盘");
            else       Log_Write(LOG_INFO, "HALT", "回撤回到 " + Util_D(dd, 2) + "%，低于暂停线，恢复扫描");
         }
      }
   }
   if(changed) Store_SaveGuards();
}

//+------------------------------------------------------------------+
//| 价位、备注、止盈价                                               |
//+------------------------------------------------------------------+
// 第 k 张单的价位 E_k = E1 − dir×k×Step（k=0 即 E1）
double Wave_Level(const SWave &w, const int k)
{
   return Util_NormPrice(w.E1 - (double)w.dir * (double)k * w.step * g_pointPerUsd);
}

// 订单备注 = 前缀 + "_W" + 波段序号 + "_" + 第几单（k 从 0 计）
string Wave_Comment(const SWave &w, const int k)
{
   return InpOrderComment + "_W" + IntegerToString((long)w.id) + "_" + IntegerToString(k);
}

// 纯函数：整组止盈价。TP_NONE / TP_TRAILING 没有固定止盈价，返回 false
bool Exit_CalcTPPure(const int mode, const int dir, const double avg, const double S, const double L, const double H,
                     const double fixedPips, const double pipSize, const double rMult, const double fib,
                     const double buf, double &tp)
{
   tp = 0.0;
   double A = H - L;
   if(mode == (int)TP_FIXED_PIPS)         tp = avg + (double)dir * fixedPips * pipSize;
   else if(mode == (int)TP_R_MULTIPLE)    tp = avg + (double)dir * rMult * MathAbs(avg - S);
   else if(mode == (int)TP_SWING_EXTREME) tp = (dir > 0) ? (H - buf) : (L + buf);
   else if(mode == (int)TP_FIB)           tp = (dir > 0) ? (L + fib * A) : (H - fib * A);
   else return false;
   return (tp > 0.0);
}

// 当前整组止盈价：均价类按已成交均价（尚未成交时先用 E1 估），几何类按冻结的波段几何
double Exit_CurrentTP()
{
   if(!g_wave.valid || g_wave.safeMode) return 0.0;
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(cnt <= 0 || avg <= 0.0) avg = g_wave.E1;
   double tp = 0.0;
   if(!Exit_CalcTPPure((int)InpTPMode, g_wave.dir, avg, g_wave.S, g_wave.L, g_wave.H, InpTPFixedPips, InpPipSize,
                       InpTPRMultiple, InpTPFib, InpTPBufUSD, tp)) return 0.0;
   return Util_NormPrice(tp);
}

void Lv_Reset()
{
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      g_lvState[k] = LV_NONE;
      g_lvVol[k] = 0.0;
      g_lvPrice[k] = 0.0;
   }
}

// 把价位 k 永久跳过（M9/G6：被过滤挡住或被价格穿过的价位，之后不得在更差价位补挂/补加）
void Lv_Skip(const int k, const string reason)
{
   if(k < 0 || k >= TP37_MAX_LEVELS) return;
   if((g_wave.skipMask & (1 << k)) != 0 && g_lvState[k] == LV_SKIPPED) return;
   g_wave.skipMask |= (1 << k);
   if(g_lvState[k] == LV_NONE) g_lvState[k] = LV_SKIPPED;
   Log_Write(LOG_INFO, "SKIP", "价位 k=" + Util_I(k) + " E_k=" + Util_P(Wave_Level(g_wave, k)) + " 永久跳过: " + reason);
}

bool Lv_HasPending()
{
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      if(g_lvState[k] == LV_PENDING) return true;
   }
   return false;
}

// 价格是否已到或穿过价位 k（买入限价在 Ask<=价位 时成交；卖出限价在 Bid>=价位 时成交）
bool Lv_Crossed(const int k)
{
   double lvl = Wave_Level(g_wave, k);
   if(g_wave.dir > 0) return (g_tick.ask <= lvl);
   return (g_tick.bid >= lvl);
}

//+------------------------------------------------------------------+
//| EntryManager：布防、挂整组限价单、撤销、重挂（第 8.5 节）        |
//+------------------------------------------------------------------+
// 一次挂出 k=0..n 的全部限价单，每张都带 SL=S 和 TP。任一张失败返回 false（由调用方撤销整组）
bool Arm_PlaceAllLimits(SWave &w)
{
   double tp = InpUseServerTP ? Exit_CurrentTP() : 0.0;
   for(int k = 0; k <= w.nPlanned && k < TP37_MAX_LEVELS; k++)
   {
      if((w.skipMask & (1 << k)) != 0) continue;
      if(g_lvState[k] != LV_NONE) continue;
      double price = Wave_Level(w, k);
      double tpSend = tp;
      if(tpSend > 0.0 && ((w.dir > 0 && tpSend <= price) || (w.dir < 0 && tpSend >= price))) tpSend = 0.0;
      ulong ticket = 0;
      bool ok = false;
      // 同一波段每张单手数相同（w.lot 在布防时锁定，不重算、不倍增）
      if(w.dir > 0) ok = Trade_BuyLimit(w.lot, price, w.S, tpSend, Wave_Comment(w, k), ticket);
      else          ok = Trade_SellLimit(w.lot, price, w.S, tpSend, Wave_Comment(w, k), ticket);
      if(!ok) return false;
      w.pendingTickets[k] = ticket;
      g_lvState[k] = LV_PENDING;
   }
   return true;
}

// 撤销本 EA 全部未成交挂单。返回 true 表示挂单列表里已没有本 EA 的单
bool Arm_CancelPendings(const string reason)
{
   bool allGone = true;
   int cancelled = 0;
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      if(g_lvState[k] != LV_PENDING) continue;
      ulong tk = g_wave.pendingTickets[k];
      if(tk == 0)
      {
         g_lvState[k] = (g_lvVol[k] > 0.0) ? LV_FILLED : LV_NONE;
         continue;
      }
      if(!Trade_DeleteOrder(tk)) { allGone = false; continue; }
      // 已不在挂单列表：可能是被撤销，也可能刚好成交。有新成交则保留给 Fill_Process 记账
      double pv = 0.0, pp = 0.0;
      int st = Ord_Probe(tk, pv, pp);
      if(st == 2 && pv > g_lvVol[k] + g_volStep * 0.5) continue;
      g_lvState[k] = (g_lvVol[k] > 0.0) ? LV_FILLED : LV_NONE;
      g_wave.pendingTickets[k] = 0;
      cancelled++;
   }
   //--- 清扫未跟踪的本 EA 挂单（例如恢复时发现的残留）
   ulong ords[];
   int no = Ord_Collect(ords);
   for(int i = 0; i < no; i++)
   {
      bool tracked = false;
      for(int j = 0; j < TP37_MAX_LEVELS; j++)
      {
         if(g_lvState[j] == LV_PENDING && g_wave.pendingTickets[j] == ords[i]) { tracked = true; break; }
      }
      if(tracked) { allGone = false; continue; }
      if(Trade_DeleteOrder(ords[i])) cancelled++;
      else allGone = false;
   }
   if(cancelled > 0) Log_Write(LOG_INFO, "ARM", "撤销未成交挂单 " + Util_I(cancelled) + " 张: " + reason);
   return allGone;
}

// 窗口结束后的下一根 K 线：只重挂尚未跳过且价格未穿过的价位。返回 true 表示没有需要再处理的价位
bool Arm_RehangUnskipped(SWave &w)
{
   if(g_cfg.entryMode != (int)ENTRY_LIMIT) return true;
   if(w.safeMode || w.trailActive) return true;
   if(g_killed || g_haltedToday || g_haltedWeek || g_ddPaused || InpManualPause) return false;
   string why = "";
   if(!Guard_AllForArm(why)) return false;
   double tp = InpUseServerTP ? Exit_CurrentTP() : 0.0;
   double minDist = MathMax(Util_StopsDist(), Util_FreezeDist());
   bool done = true;
   for(int k = 0; k <= w.nPlanned && k < TP37_MAX_LEVELS; k++)
   {
      if(g_lvState[k] != LV_NONE) continue;
      if((w.skipMask & (1 << k)) != 0) continue;
      if(k > 0 && w.filledCount >= w.nMaxOrders) { Lv_Skip(k, "已达最大张数"); continue; }
      if(Lv_Crossed(k)) { Lv_Skip(k, "窗口期间价格已穿过，不在更差价位补挂"); continue; }
      double price = Wave_Level(w, k);
      double gap = (w.dir > 0) ? (g_tick.ask - price) : (price - g_tick.bid);
      if(gap <= minDist) { done = false; continue; }                // 离现价太近挂不出：下一根再试
      double tpSend = tp;
      if(tpSend > 0.0 && ((w.dir > 0 && tpSend <= price) || (w.dir < 0 && tpSend >= price))) tpSend = 0.0;
      ulong ticket = 0;
      bool ok = false;
      if(w.dir > 0) ok = Trade_BuyLimit(w.lot, price, w.S, tpSend, Wave_Comment(w, k), ticket);
      else          ok = Trade_SellLimit(w.lot, price, w.S, tpSend, Wave_Comment(w, k), ticket);
      if(!ok) { Lv_Skip(k, "重挂失败"); continue; }
      w.pendingTickets[k] = ticket;
      g_lvState[k] = LV_PENDING;
      Log_Write(LOG_INFO, "ARM", "窗口结束，重挂 k=" + Util_I(k) + " 价=" + Util_P(price) + " SL=" + Util_P(w.S));
   }
   if(done) g_pendPulled = false;
   Store_SaveAll();
   return done;
}

// 候选已通过扫描：算手数 → 冻结 → 挂出整组限价单。fromReplay=true 表示候选来自启动重放（保留原布防时间）
bool Arm_Commit(SWave &cand, string &why, const bool fromReplay)
{
   why = "";
   if(g_wavesToday >= InpMaxWavesPerDay) { why = "当日布防次数已达 " + Util_I(InpMaxWavesPerDay); return false; }
   int n = 0;
   double lot = 0.0;
   if(!Size_Compute(cand, n, lot, why)) return false;
   datetime bar0 = iTime(_Symbol, InpTimeframe, 0);
   if(g_cfg.entryMode == (int)ENTRY_LIMIT)
   {
      // 新 K 线第一个 tick 的现价检查：已到或穿过 E1 = 迟到，不追价
      bool crossed = (cand.dir > 0) ? (g_tick.ask <= cand.E1) : (g_tick.bid >= cand.E1);
      if(crossed)
      {
         Wave_MarkHighUsed(cand.endTime, cand.dir);
         Log_Write(LOG_INFO, "WAVE_END", "END_LATE 开盘价已到或穿过 E1，不追价 " + Util_DirName(cand.dir) + " E1=" + Util_P(cand.E1) +
                   " bid=" + Util_P(g_tick.bid) + " ask=" + Util_P(g_tick.ask));
         why = "LATE";
         return false;
      }
      double gap = (cand.dir > 0) ? (g_tick.ask - cand.E1) : (cand.E1 - g_tick.bid);
      if(gap <= MathMax(Util_StopsDist(), Util_FreezeDist())) { why = "现价离 E1 太近，挂不出限价单"; return false; }
   }
   //--- 冻结并登记
   Wave_Freeze(cand);
   cand.nPlanned = n;
   cand.nMaxOrders = n + 1;
   cand.lot = lot;
   cand.id = g_nextWaveId;
   if(!fromReplay || cand.armedTime <= 0) cand.armedTime = (bar0 > 0) ? bar0 : TimeCurrent();
   g_nextWaveId++;
   g_wave = cand;
   Lv_Reset();
   g_groupSL = g_wave.S;
   g_groupTP = 0.0;
   g_pendPulled = false;
   g_recheckDone = false;
   g_firstFillTime = 0;
   g_trailExtreme = 0.0;
   g_groupTP = Exit_CurrentTP();
   Wave_MarkHighUsed(g_wave.endTime, g_wave.dir);                  // 布防即把该高点记为已用
   if(InpAddOnEnabled) Log_Warn("ADDON_WARN", "变体 A 仅限回测/模拟，未批准实盘");
   if(g_cfg.entryMode == (int)ENTRY_LIMIT)
   {
      if(!Arm_PlaceAllLimits(g_wave))
      {
         // 任一张失败（含券商拒 SL/TP）：撤销已挂的，整组不留单
         Log_Write(LOG_ERROR, "ARM", "限价单挂出失败，撤销整组");
         Exit_CloseAll(END_RISK_SKIP, "place failed");
         why = "挂单失败";
         return false;
      }
   }
   g_state = ST_ARMED;
   g_wavesToday++;
   Store_SaveAll();
   Draw_Wave(g_wave);
   string modeName = (g_cfg.stratMode == (int)STRAT_07B) ? "07B" : "07";
   string s = "id=" + Util_I((long)g_wave.id) + " dir=" + Util_DirName(g_wave.dir) + " 模式=" + modeName + " L=" + Util_P(g_wave.L) + " H=" + Util_P(g_wave.H) +
              " A=" + Util_P(g_wave.A) + " Li=" + Util_T(g_wave.startTime) + " Ei=" + Util_T(g_wave.endTime) + " nb=" + Util_I(g_wave.nb);
   s += " | 冻结强度: g=" + Util_I(g_wave.gateG) + " ADX=" + Util_D(g_wave.adxG, 2) + " +DI=" + Util_D(g_wave.pdiG, 2) + " -DI=" + Util_D(g_wave.mdiG, 2) +
        " A/ATR14[Ei]=" + Util_D(g_wave.multEi, 3) + " ER=" + Util_D(g_wave.erG, 3);
   if(g_cfg.stratMode == (int)STRAT_07B) s += " EMA斜率=" + Util_D(g_wave.slopeG, 4);
   else s += " 叶子斜率=" + Util_D(g_wave.slope07, 4);
   s += " | ATR14[bar1]=" + Util_P(g_wave.atrAtArm) + " E1=" + Util_P(g_wave.E1) + " S=" + Util_P(g_wave.S) + " D=" + Util_D(g_wave.D, 2) +
        " 守卫档位=" + Util_D(InpMinD_USD, 2) + "/" + Util_D(InpCostMaxCostToD, 2) + "/" + Util_D(InpCostMinStopPct, 2) + " " + g_lastDMinDetail;
   if(g_guardBelowG13) s += " [守卫低于 G13，仅限测试器/模拟]";
   s += " 止损变体=" + ((InpSlVariant == SL_FIXED_PCT) ? ("FIXED_PCT " + Util_D(InpStopRetracePct, 1) + "%") : "SL_ATR");
   s += " | n=" + Util_I(g_wave.nPlanned) + " lot=" + Util_Lot(g_wave.lot) + " budgetLoss=" + Util_D(g_wave.budgetLoss, 2) + " stressLoss=" + Util_D(g_wave.stressLoss, 2) +
        " TP=" + Util_P(g_groupTP) + " 入场=" + ((g_cfg.entryMode == (int)ENTRY_LIMIT) ? "LIMIT" : "MARKET");
   if(InpAddOnEnabled) s += " [变体 A 仅限回测/模拟，未批准实盘]";
   else s += " [变体 B]";
   if(fromReplay) s += " [启动重放得到]";
   Log_Write(LOG_INFO, "WAVE_ARMED", s);
   return true;
}

// 新 K 线、ST_SCAN、守卫通过时尝试布防
bool Arm_Try()
{
   if(!g_indReady) return false;
   if(g_killed || g_haltedToday || g_haltedWeek || g_ddPaused || InpManualPause)
   {
      Log_Throttled(LOG_DEBUG, "GUARD:halt", "停开新波段: killed=" + Util_B(g_killed) + " 日=" + Util_B(g_haltedToday) + " 周=" + Util_B(g_haltedWeek) +
                    " 回撤暂停=" + Util_B(g_ddPaused) + " 手动暂停=" + Util_B(InpManualPause), 3600);
      return false;
   }
   string why = "";
   if(!Guard_AllForArm(why))
   {
      Log_Throttled(LOG_INFO, "GUARD:" + why, "本根不布防: " + why, 3600);
      return false;
   }
   SWave cand;
   ZeroMemory(cand);
   int r = Scan_Evaluate(cand, why);
   if(r == 2) { Store_SaveAll(); return false; }                   // 迟到：已用高点集合有变化
   if(r != 1) return false;
   if(!Arm_Commit(cand, why, false))
   {
      if(why != "COST_GUARD" && why != "LATE" && Log_Once("RISK_SKIP|" + Util_I((long)cand.endTime) + "|" + why))
         Log_Write(LOG_INFO, "RISK_SKIP", "通过趋势判定但未布防: " + why + " " + Util_DirName(cand.dir) + " A=" + Util_P(cand.A) + " D=" + Util_D(cand.D, 2) +
                   " Ei=" + Util_T(cand.endTime));
      return false;
   }
   return true;
}

//+------------------------------------------------------------------+
//| 成交记账（限价单成交 / 市价对照）                                |
//+------------------------------------------------------------------+
// 记录价位 k 的成交：按实际手数记账，不补足差额；第一单成交后做预算复核（G4）并同步整组 TP
void Fill_Record(const int k, const double vol, const double price, const bool final)
{
   bool first = (g_wave.filledCount == 0);
   if(g_lvVol[k] <= 0.0) g_wave.filledCount++;
   g_lvVol[k] = vol;
   g_lvPrice[k] = price;
   if(final) g_lvState[k] = LV_FILLED;
   double sumV = 0.0;
   for(int j = 0; j < TP37_MAX_LEVELS; j++) sumV += g_lvVol[j];
   g_wave.filledVolume = sumV;
   double lvl = Wave_Level(g_wave, k);
   double slip = (g_wave.dir > 0) ? (price - lvl) : (lvl - price);      // >0 表示比计划价更差
   bool partial = (vol < g_wave.lot - g_volStep * 0.5);
   string tag = (k == 0) ? "ENTRY" : "ADD";
   Log_Write(LOG_INFO, tag, "FILL k=" + Util_I(k) + " 成交价=" + Util_P(price) + " 计划价=" + Util_P(lvl) + " 请求手数=" + Util_Lot(g_wave.lot) +
             " 实际手数=" + Util_Lot(vol) + (partial ? " (部分成交，按实际手数记账，不补足)" : "") + " SL=" + Util_P(g_wave.S) + " TP=" + Util_P(g_groupTP) +
             " 滑点=" + Util_D(slip, 2) + " 已成交张数=" + Util_I(g_wave.filledCount) + " 总手数=" + Util_Lot(g_wave.filledVolume));
   if(first)
   {
      g_wave.entered = true;
      g_wave.entry0Fill = price;
      g_firstFillTime = TimeCurrent();
      g_state = ST_IN_POSITION;
   }
   if(!g_recheckDone)
   {
      g_recheckDone = true;
      Size_RecheckAfterFill(g_wave, price);
   }
   Draw_Arrow(g_wave, k, price);
   Store_SaveAll();
   Exit_SyncGroupTP();                          // 失败会整组平仓（END_SYNC_FAIL）
}

// 每个 tick 调用：确认限价单的新成交。同一 tick 至多确认一张新成交。返回 true=有新成交
bool Fill_Process()
{
   if(!g_wave.valid) return false;
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      if(g_lvState[k] != LV_PENDING) continue;
      ulong tk = g_wave.pendingTickets[k];
      if(tk == 0) { g_lvState[k] = (g_lvVol[k] > 0.0) ? LV_FILLED : LV_NONE; continue; }
      double vol = 0.0, price = 0.0;
      int st = Ord_Probe(tk, vol, price);
      if(st == 0 || st == -1) continue;
      if(st == 3)
      {
         // 挂单已不存在且没有成交（被外部撤销/过期/拒绝）：该价位永久跳过，不补挂
         g_wave.pendingTickets[k] = 0;
         if(g_lvVol[k] > 0.0) g_lvState[k] = LV_FILLED;
         else
         {
            g_lvState[k] = LV_NONE;
            Lv_Skip(k, "挂单已不存在（被撤销/过期/拒绝）");
         }
         Store_SaveAll();
         continue;
      }
      if(vol <= g_lvVol[k] + g_volStep * 0.5)
      {
         if(st == 2) g_lvState[k] = LV_FILLED;
         continue;                              // 没有新增成交量
      }
      Fill_Record(k, vol, price, st == 2);
      return true;
   }
   //--- 兜底：ARMED 状态下出现了没有对应记录的本 EA 持仓（成交记录未同步等），按第一单成交采纳
   if(g_state == ST_ARMED && g_wave.filledCount == 0)
   {
      double avg = 0.0, v = 0.0, fl = 0.0;
      int cnt = 0;
      Group_Stats(avg, v, fl, cnt);
      if(cnt > 0 && v > 0.0)
      {
         Log_Warn("RECOVER", "发现未登记的持仓，按第一单成交采纳 手数=" + Util_Lot(v) + " 均价=" + Util_P(avg));
         Fill_Record(0, v, avg, g_lvState[0] != LV_PENDING);
         return true;
      }
   }
   return false;
}

// ENTRY_MARKET（仅研究/对照）：价格触及下一个未成交且未跳过的价位时开市价单。同一 tick 至多一单
bool Mkt_Try()
{
   if(g_cfg.entryMode != (int)ENTRY_MARKET) return false;
   if(!g_wave.valid || g_wave.safeMode || g_wave.trailActive) return false;
   int k = -1;
   for(int i = 0; i <= g_wave.nPlanned && i < TP37_MAX_LEVELS; i++)
   {
      if(g_lvState[i] == LV_NONE && (g_wave.skipMask & (1 << i)) == 0) { k = i; break; }
   }
   if(k < 0) return false;
   if(k > 0 && g_wave.filledCount == 0) return false;
   if(!Lv_Crossed(k)) return false;
   double px = (g_wave.dir > 0) ? g_tick.ask : g_tick.bid;
   string why = "";
   if(k == 0)
   {
      // 不追价：回调已超过 InpLateEntryMaxPct 时不入场（等价格回到窗口内，或波段被撤销）
      if(Wave_RetracePct(g_wave.dir, g_wave.L, g_wave.H, px) > InpLateEntryMaxPct + 1e-9)
      {
         Log_Throttled(LOG_INFO, "GUARD:late_window", "价格已超过入场窗口上限 " + Util_D(InpLateEntryMaxPct, 1) + "%，不追价", 3600);
         return false;
      }
      if(g_killed || g_haltedToday || g_haltedWeek || g_ddPaused || InpManualPause) return false;
      if(!Guard_AllForArm(why))
      {
         Log_Throttled(LOG_INFO, "GUARD:" + why, "触及 E1 但守卫不通过: " + why, 600);
         return false;
      }
   }
   else
   {
      // 加仓价位：守卫不通过则永久跳过，不得等过滤解除后在更差价位补加
      if(g_wave.filledCount >= g_wave.nMaxOrders) { Lv_Skip(k, "已达最大张数"); Store_SaveAll(); return false; }
      if(g_killed || g_haltedToday || g_haltedWeek || g_ddPaused || InpManualPause) { Lv_Skip(k, "熔断或手动暂停"); Store_SaveAll(); return false; }
      if(!Guard_AllForArm(why)) { Lv_Skip(k, why); Store_SaveAll(); return false; }
      double distS = MathAbs(px - g_wave.S);
      if(distS < MathMax(InpMinAddToStopUSD, 2.0 * Util_SpreadUSD()) * g_pointPerUsd) { Lv_Skip(k, "离止损太近"); Store_SaveAll(); return false; }
   }
   double tp = InpUseServerTP ? Exit_CurrentTP() : 0.0;
   ulong ticket = 0;
   double fp = 0.0, fv = 0.0;
   // 手数恒为布防时锁定的 g_wave.lot；SL 随请求一起发送
   if(!Trade_OpenMarket(g_wave.dir, g_wave.lot, g_wave.S, tp, Wave_Comment(g_wave, k), ticket, fp, fv))
   {
      Lv_Skip(k, "市价单失败（已重试 " + Util_I(InpMaxOrderRetries) + " 次）");
      Store_SaveAll();
      if(k == 0) Exit_CloseAll(END_RISK_SKIP, "market entry failed");
      return false;
   }
   g_wave.pendingTickets[k] = ticket;
   Fill_Record(k, fv, fp, true);
   return true;
}

//+------------------------------------------------------------------+
//| AddOnManager（第 8.6 节）                                        |
//| 限价模式：加仓单在布防时已挂出，这里只处理过滤窗口、永久跳过与   |
//| 窗口结束后的重挂；市价对照模式：触及价位时加仓                   |
//+------------------------------------------------------------------+
// 过滤窗口与永久跳过（限价模式；ARMED 与 IN_POSITION 共用）。返回 false 表示波段已被结束
bool Pend_Manage(const bool newBar)
{
   if(!g_wave.valid || g_wave.safeMode) return true;
   if(g_cfg.entryMode != (int)ENTRY_LIMIT) return true;
   string why = "";
   bool blocked = Guard_WindowBlocked(why);
   //--- 窗口开始：撤销未成交挂单（按 tick 检查，比「只在新 K 线」更保守）
   if(blocked && !g_pendPulled && Lv_HasPending())
   {
      Log_Write(LOG_INFO, "NEWS", "过滤窗口开始（" + why + "）：撤销未成交挂单，窗口内不挂单、不加仓");
      Arm_CancelPendings("WINDOW " + why);
      g_pendPulled = true;
      Store_SaveAll();
   }
   //--- 回撤暂停：不再加仓（已成交部分按原 SL/TP 管理）
   if(g_ddPaused && Lv_HasPending() && g_wave.filledCount > 0)
   {
      Arm_CancelPendings("回撤暂停，不再加仓");
      for(int j = 1; j <= g_wave.nPlanned && j < TP37_MAX_LEVELS; j++)
      {
         if(g_lvState[j] == LV_NONE) Lv_Skip(j, "回撤暂停");
      }
      Store_SaveAll();
   }
   //--- 没有挂着的价位一旦被价格穿过，永久跳过
   bool changed = false;
   for(int k = 0; k <= g_wave.nPlanned && k < TP37_MAX_LEVELS; k++)
   {
      if(g_lvState[k] != LV_NONE) continue;
      if((g_wave.skipMask & (1 << k)) != 0) continue;
      if(Lv_Crossed(k))
      {
         Lv_Skip(k, "未挂单期间价格已到或穿过该价位");
         changed = true;
      }
   }
   if(changed) Store_SaveAll();
   //--- 第一单价位被跳过且没有任何成交：波段结束，不追价
   if(g_wave.filledCount == 0 && (g_wave.skipMask & 1) != 0)
   {
      Exit_CloseAll(END_LATE, "E1 已被穿过且未成交，不追价");
      return false;
   }
   //--- 窗口结束后的下一根 K 线：只重挂未跳过且未被穿过的价位
   if(newBar && !blocked)
   {
      bool need = false;
      for(int m = 0; m <= g_wave.nPlanned && m < TP37_MAX_LEVELS; m++)
      {
         if(g_lvState[m] == LV_NONE && (g_wave.skipMask & (1 << m)) == 0) { need = true; break; }
      }
      if(need) Arm_RehangUnskipped(g_wave);
      else g_pendPulled = false;
      if(g_wave.valid && g_wave.filledCount == 0 && (g_wave.skipMask & 1) != 0)
      {
         Exit_CloseAll(END_LATE, "E1 无法重挂，不追价");
         return false;
      }
   }
   return true;
}

// 持仓中：处理新成交（同一 tick 至多一张）与加仓位管理
void Add_Manage(const bool newBar)
{
   if(!g_wave.valid || g_state != ST_IN_POSITION) return;
   if(g_cfg.entryMode == (int)ENTRY_LIMIT)
   {
      if(Fill_Process()) return;
      Pend_Manage(newBar);
   }
   else Mkt_Try();
}

//+------------------------------------------------------------------+
//| ExitManager：止盈、软止损、保本、移动止损、同步失败即整组平仓    |
//+------------------------------------------------------------------+
// 把整组止盈价写入每笔持仓和未成交挂单。任一修改失败（重试后仍失败）→ 立即整组平仓（S4/M12）
bool Exit_SyncGroupTP()
{
   if(!g_wave.valid || g_wave.safeMode) return true;
   double tp = Exit_CurrentTP();
   g_groupTP = tp;
   if(!InpUseServerTP) return true;
   double tol = g_tickSize * 0.5;
   bool fail = false;
   ulong pos[];
   int np = Pos_Collect(pos);
   for(int i = 0; i < np; i++)
   {
      if(!PositionSelectByTicket(pos[i])) continue;
      double curTP = PositionGetDouble(POSITION_TP);
      double curSL = PositionGetDouble(POSITION_SL);
      if(MathAbs(curTP - tp) <= tol) continue;
      if(curSL <= 0.0) curSL = g_groupSL;
      if(!Trade_ModifySLTP(pos[i], curSL, tp)) fail = true;
   }
   for(int k = 0; k < TP37_MAX_LEVELS && !fail; k++)
   {
      if(g_lvState[k] != LV_PENDING) continue;
      ulong tk = g_wave.pendingTickets[k];
      if(tk == 0 || !OrderSelect(tk)) continue;
      double oTP = OrderGetDouble(ORDER_TP);
      double oSL = OrderGetDouble(ORDER_SL);
      if(MathAbs(oTP - tp) <= tol) continue;
      if(oSL <= 0.0) oSL = g_wave.S;
      if(!Trade_ModifyOrder(tk, oSL, tp)) fail = true;
   }
   if(!fail) return true;
   Util_RefreshTick();
   bool reached = (tp > 0.0) && ((g_wave.dir > 0 && g_tick.bid >= tp) || (g_wave.dir < 0 && g_tick.ask <= tp));
   if(reached)
   {
      Log_Write(LOG_INFO, "TP", "同步 TP 时价格已到止盈价 " + Util_P(tp) + "，整组平仓");
      Exit_CloseAll(END_TAKE_PROFIT, "tp reached");
   }
   else
   {
      Log_Write(LOG_ERROR, "SYNC_FAIL", "整组 TP 同步失败 tp=" + Util_P(tp) + "，立即整组平仓");
      Exit_CloseAll(END_SYNC_FAIL, "tp sync failed");
   }
   return false;
}

// 任何本 EA 持仓或挂单缺 SL 或 SL 比整组止损更宽 → 立即修改；补不上就整组平仓 / 撤销该挂单
bool Exit_EnsureStops()
{
   if(!g_wave.valid || g_groupSL <= 0.0) return true;
   double tol = g_tickSize * 0.5;
   ulong pos[];
   int np = Pos_Collect(pos);
   for(int i = 0; i < np; i++)
   {
      if(!PositionSelectByTicket(pos[i])) continue;
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      bool isBuy = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      bool need = (curSL <= 0.0);
      if(!need) need = isBuy ? (curSL < g_groupSL - tol) : (curSL > g_groupSL + tol);
      if(!need) continue;
      if(!Trade_ModifySLTP(pos[i], g_groupSL, curTP))
      {
         Log_Write(LOG_ERROR, "SYNC_FAIL", "持仓 " + Util_I((long)pos[i]) + " 的 SL 补不上（目标 " + Util_P(g_groupSL) + "），整组平仓");
         Exit_CloseAll(END_SYNC_FAIL, "sl sync failed");
         return false;
      }
      Log_Write(LOG_INFO, "STOP", "持仓 " + Util_I((long)pos[i]) + " SL 已设为 " + Util_P(g_groupSL));
   }
   for(int k = 0; k < TP37_MAX_LEVELS; k++)
   {
      if(g_lvState[k] != LV_PENDING) continue;
      ulong tk = g_wave.pendingTickets[k];
      if(tk == 0 || !OrderSelect(tk)) continue;
      double oSL = OrderGetDouble(ORDER_SL);
      double oTP = OrderGetDouble(ORDER_TP);
      if(oSL > 0.0 && MathAbs(oSL - g_wave.S) <= tol) continue;
      if(!Trade_ModifyOrder(tk, g_wave.S, oTP))
      {
         Log_Write(LOG_ERROR, "SYNC_FAIL", "挂单 " + Util_I((long)tk) + " 的 SL 补不上，撤销该挂单");
         if(Trade_DeleteOrder(tk))
         {
            g_wave.pendingTickets[k] = 0;
            g_lvState[k] = (g_lvVol[k] > 0.0) ? LV_FILLED : LV_NONE;
            Lv_Skip(k, "挂单 SL 补不上");
         }
      }
   }
   return true;
}

// 整组平仓 + 撤销全部挂单。未全部完成时置 g_closing，之后每个 tick 重试；全部完成后 Wave_End
bool Exit_CloseAll(const ENUM_WAVE_END_REASON r, const string msg)
{
   if(!g_closing)
   {
      g_closing = true;
      g_closeReason = r;
      g_closeMsg = msg;
   }
   bool pendGone = Arm_CancelPendings("CLOSE_ALL " + EnumToString(g_closeReason));
   ulong pos[];
   int np = Pos_Collect(pos);
   bool posGone = true;
   for(int i = 0; i < np; i++)
   {
      if(!Trade_Close(pos[i])) posGone = false;
   }
   if(posGone)
   {
      ulong chk[];
      if(Pos_Collect(chk) > 0) posGone = false;
   }
   if(pendGone && posGone)
   {
      g_closing = false;
      Wave_End(g_closeReason, g_closeMsg);
      return true;
   }
   Log_Throttled(LOG_ERROR, "TRADE_ERR:closeall", "整组平仓/撤单未完成，下个 tick 重试 原因=" + EnumToString(g_closeReason), 60);
   return false;
}

// 持仓已被服务器端 SL/TP（或外部）全部平掉：按成交历史判断原因，撤销剩余挂单并结束波段
void Exit_OnPositionsGone()
{
   double pnl = 0.0, outPx = 0.0;
   ENUM_DEAL_REASON dr = DEAL_REASON_CLIENT;
   bool found = false;
   Hist_Summary((datetime)(g_wave.armedTime - 60), pnl, outPx, dr, found);
   ENUM_WAVE_END_REASON r = END_MANUAL;
   bool tightened = g_wave.trailActive || (g_wave.S > 0.0 && MathAbs(g_groupSL - g_wave.S) > g_tickSize * 0.5);
   if(found && dr == DEAL_REASON_TP) r = END_TAKE_PROFIT;
   else if(found && (dr == DEAL_REASON_SL || dr == DEAL_REASON_SO)) r = tightened ? END_TRAIL : END_STOPPED;
   else if(!found)
   {
      // 成交历史尚未同步：按现价相对止损/止盈的位置推断
      bool atStop = (g_wave.dir > 0) ? (g_tick.bid <= g_groupSL + g_wave.D * 0.25) : (g_tick.ask >= g_groupSL - g_wave.D * 0.25);
      if(atStop) r = tightened ? END_TRAIL : END_STOPPED;
      else if(g_groupTP > 0.0) r = END_TAKE_PROFIT;
   }
   Exit_CloseAll(r, "positions closed by server/external");
}

// 持仓管理：先出场（软止损/软止盈），再确保 SL，再保本/移动止损
void Exit_Manage()
{
   if(!g_wave.valid) return;
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(cnt == 0)
   {
      if(g_wave.filledVolume > 0.0) Exit_OnPositionsGone();
      return;
   }
   int dir = g_wave.dir;
   double bid = g_tick.bid, ask = g_tick.ask;
   //--- 软止损（服务器端 SL 的兜底）
   if(g_groupSL > 0.0 && ((dir > 0 && bid <= g_groupSL) || (dir < 0 && ask >= g_groupSL)))
   {
      bool tightened = g_wave.trailActive || MathAbs(g_groupSL - g_wave.S) > g_tickSize * 0.5;
      Log_Write(LOG_INFO, "STOP", "价格触及整组止损 " + Util_P(g_groupSL) + " bid=" + Util_P(bid) + " ask=" + Util_P(ask) + "，整组平仓");
      Exit_CloseAll(tightened ? END_TRAIL : END_STOPPED, "soft stop");
      return;
   }
   //--- 软止盈（InpUseServerTP=false 时的唯一止盈路径；=true 时作兜底）
   if(g_groupTP > 0.0 && ((dir > 0 && bid >= g_groupTP) || (dir < 0 && ask <= g_groupTP)))
   {
      Log_Write(LOG_INFO, "TP", "价格到达整组止盈 " + Util_P(g_groupTP) + "，整组平仓");
      Exit_CloseAll(END_TAKE_PROFIT, "soft tp");
      return;
   }
   if(!Exit_EnsureStops()) return;
   if(g_wave.safeMode) return;                  // safe-mode：只保证止损与出场，不做保本/移动止损
   double R = MathAbs(avg - g_wave.S);
   if(R <= 0.0) return;
   double profitDist = (dir > 0) ? (bid - avg) : (avg - ask);
   double minDist = MathMax(Util_StopsDist(), Util_FreezeDist());
   //--- 保本：整组浮盈 ≥ InpBeTriggerR×R 时把 SL 移到均价（只收紧，不得放宽于原 S）
   if(InpBeTriggerR > 0.0 && profitDist >= InpBeTriggerR * R)
   {
      double be = Util_NormPrice(avg);
      bool tighter = (dir > 0) ? (be > g_groupSL + g_tickSize * 0.5) : (be < g_groupSL - g_tickSize * 0.5);
      bool valid = (dir > 0) ? (bid - be > minDist) : (be - ask > minDist);
      if(tighter && valid)
      {
         g_groupSL = be;
         Log_Write(LOG_INFO, "STOP", "保本：整组浮盈达到 " + Util_D(InpBeTriggerR, 2) + "R，SL 移到均价 " + Util_P(be) + "，撤销未成交挂单");
         Arm_CancelPendings("保本后不再加仓");
         for(int j = 1; j <= g_wave.nPlanned && j < TP37_MAX_LEVELS; j++)
         {
            if(g_lvState[j] == LV_NONE) Lv_Skip(j, "保本后不再加仓");
         }
         Store_SaveAll();
         if(!Exit_EnsureStops()) return;
      }
   }
   //--- 移动止损（TP_TRAILING）：浮盈 ≥ InpTrailStartR×R 后启动；SL = 启动后最高/最低价 ∓ InpTrailATRMult×ATR14，只收紧
   if(InpTPMode == TP_TRAILING)
   {
      if(!g_wave.trailActive && profitDist >= InpTrailStartR * R)
      {
         g_wave.trailActive = true;
         g_trailExtreme = (dir > 0) ? bid : ask;
         g_wave.trailSL = g_groupSL;
         Log_Write(LOG_INFO, "STOP", "移动止损启动：浮盈达到 " + Util_D(InpTrailStartR, 2) + "R，撤销未成交挂单，不再加仓");
         Arm_CancelPendings("移动止损启动");
         for(int j2 = 1; j2 <= g_wave.nPlanned && j2 < TP37_MAX_LEVELS; j2++)
         {
            if(g_lvState[j2] == LV_NONE) Lv_Skip(j2, "移动止损启动");
         }
         Store_SaveAll();
      }
      if(g_wave.trailActive)
      {
         if(dir > 0 && bid > g_trailExtreme) g_trailExtreme = bid;
         if(dir < 0 && ask < g_trailExtreme) g_trailExtreme = ask;
         int kb = g_ind[0].n - 1;
         double atr = (kb >= 0 && g_ind[0].atr[kb] != EMPTY_VALUE) ? g_ind[0].atr[kb] : g_wave.atrAtArm;
         double cand = Util_NormPrice(g_trailExtreme - (double)dir * InpTrailATRMult * atr);
         // 每次至少收紧 0.1×ATR（且不小于 10 个 tick / 1 pip）才改单，避免每个 tick 都向服务器发修改请求
         double stepMin = MathMax(MathMax(g_tickSize * 10.0, InpPipSize), 0.1 * atr);
         bool better = (dir > 0) ? (cand >= g_groupSL + stepMin) : (cand <= g_groupSL - stepMin);
         bool valid2 = (dir > 0) ? (bid - cand > minDist) : (cand - ask > minDist);
         if(better && valid2)
         {
            g_groupSL = cand;
            g_wave.trailSL = cand;
            Store_SaveAll();
            Log_Write(LOG_DEBUG, "STOP", "移动止损收紧到 " + Util_P(cand));
            if(!Exit_EnsureStops()) return;
         }
      }
   }
}

//+------------------------------------------------------------------+
//| 波段结束                                                         |
//+------------------------------------------------------------------+
void Wave_End(const ENUM_WAVE_END_REASON r, const string msg)
{
   if(g_wave.valid)
   {
      double pnl = 0.0, outPx = 0.0;
      ENUM_DEAL_REASON dr = DEAL_REASON_CLIENT;
      bool found = false;
      if(g_wave.entered) Hist_Summary((datetime)(g_wave.armedTime - 60), pnl, outPx, dr, found);
      if(outPx <= 0.0) outPx = g_tickValid ? g_tick.bid : 0.0;
      double ratio = (g_wave.budgetLoss > 0.0 && pnl < 0.0) ? (-pnl / g_wave.budgetLoss) : 0.0;
      Log_Write(LOG_INFO, "WAVE_END", "id=" + Util_I((long)g_wave.id) + " 原因=" + EnumToString(r) + " (" + msg + ") 价格=" + Util_P(outPx) +
                " 计划S=" + Util_P(g_wave.S) + " 实际盈亏=" + Util_D(pnl, 2) + " 预算亏损=" + Util_D(g_wave.budgetLoss, 2) +
                " 实际/预算=" + Util_D(ratio, 2) + " 成交张数=" + Util_I(g_wave.filledCount) + " 成交手数=" + Util_Lot(g_wave.filledVolume));
      if(ratio > 1.0) Log_Warn("WAVE_END", "实际亏损超过预算（跳空/滑点），已计入日/周/回撤熔断");
      if(!g_wave.safeMode)
      {
         Wave_MarkHighUsed(g_wave.endTime, g_wave.dir);
         if(r == END_STOPPED || r == END_GAP_PAST_STOP) Wave_MarkLowExhaustedEx(g_wave.startTime, g_wave.dir, true);
         else if(g_wave.entered) Wave_MarkLowExhaustedEx(g_wave.startTime, g_wave.dir, false);
      }
      //--- 连亏：止损结束 +1；止盈清零；其它原因按盈亏正负（盈利清零，亏损不变）
      if(g_wave.entered)
      {
         if(r == END_STOPPED || r == END_GAP_PAST_STOP) g_consecLosses++;
         else if(r == END_TAKE_PROFIT) g_consecLosses = 0;
         else if(pnl > 0.0) g_consecLosses = 0;
         if(g_consecLosses >= InpMaxConsecLosses && !g_haltedToday)
         {
            g_haltedToday = true;
            Log_Write(LOG_ERROR, "HALT", "连续亏损 " + Util_I(g_consecLosses) + " 个波段，当日停止");
         }
      }
      Draw_MarkWaveEnded(g_wave, r);
   }
   g_lastEndReason = r;
   ZeroMemory(g_wave);
   Lv_Reset();
   g_state = ST_SCAN;
   g_pendPulled = false;
   g_groupSL = 0.0;
   g_groupTP = 0.0;
   g_recheckDone = false;
   g_firstFillTime = 0;
   g_trailExtreme = 0.0;
   Store_SaveAll();
}

//+------------------------------------------------------------------+
//| 启动重放（规格 3.9 + 07b 2.8）与指标同步                         |
//+------------------------------------------------------------------+
// 实盘/回测每根新收盘 K 线调用一次：把尚未喂入的已收盘 K 线按时间顺序喂给两套指标（正常情况下只有 1 根）。
// 返回新喂入的根数；不在 tick 里对未收盘 K 线喂指标
int Ind_SyncToBar1()
{
   if(!g_indReady) return 0;
   int n0 = g_ind[0].n;
   if(n0 <= 0) return 0;
   datetime lastT = g_ind[0].t[n0 - 1];
   MqlRates rr[];
   int got = CopyRates(_Symbol, InpTimeframe, 1, 64, rr);          // 最近 64 根已收盘（旧 → 新）
   if(got <= 0) return 0;
   if(rr[0].time > lastT && got >= 64)
   {
      // 漏掉的根数超过 64（长时间断线）：重新播种，日志标明
      Log_Warn("RECOVER", "指标数组落后超过 64 根，重新播种");
      Scan_ReplayCore(false);
      return 0;
   }
   int fed = 0;
   for(int i = 0; i < got; i++)
   {
      if(rr[i].time <= lastT) continue;
      Ind_FeedBar(g_ind[0], rr[i].time, rr[i].open, rr[i].high, rr[i].low, rr[i].close);
      Ind_FeedBar(g_ind[1], rr[i].time, rr[i].open, rr[i].high, rr[i].low, rr[i].close);
      fed++;
   }
   if(fed > 1) Log_Warn("RECOVER", "一次补喂了 " + Util_I(fed) + " 根已收盘 K 线（期间的信号已错过，不补单）");
   return fed;
}

// 虚拟状态机的一步：指标已喂到序号 i 这一根（当时的 bar1）。返回 true 表示这一根发生了虚拟布防。
// 调用与实盘新 K 线相同的评估函数（Scan_EvaluateCore）；虚拟挂单不实挂，后续 K 线触及 E1 视为该波段已成交过（不补单）。
// 重放不模拟账户相关的事件（净值、点差、熔断），只用确定性的规则（几何、趋势判定、时段、新闻文件、成本守卫的静态部分）。
// pure=true（仅自测 S15 用）：不做时段/新闻守卫、成本守卫与每日次数限制，方向固定双向，虚拟止盈取波段极值，
// 这样结果只取决于喂入的序列与 g_cfg，不依赖终端和 input
bool Replay_Step(SVirt &v, const int i, const datetime barTime, const double hi, const double lo, const int ps,
                 const int maxWait, const bool pure)
{
   datetime tNext = (datetime)(barTime + ps);                      // 当时 bar0 的开盘时间
   if(v.state == 1)
   {
      bool touched = (v.w.dir > 0) ? (lo <= v.w.E1) : (hi >= v.w.E1);
      if(touched)
      {
         v.state = 2;                           // 虚拟成交：该波段已用过，之后不补单
         v.tp = (v.w.dir > 0) ? v.w.H : v.w.L;
         if(!pure)
         {
            double tpx = 0.0;
            if(Exit_CalcTPPure((int)InpTPMode, v.w.dir, v.w.E1, v.w.S, v.w.L, v.w.H, InpTPFixedPips, InpPipSize, InpTPRMultiple,
                               InpTPFib, InpTPBufUSD, tpx)) v.tp = tpx;
         }
      }
      else
      {
         bool newExt = (v.w.dir > 0) ? (hi > v.w.H + TP37_EPS) : (lo < v.w.L - TP37_EPS);
         bool expired = (i - v.armIdx >= maxWait);
         bool recheck = Gate_RecheckVirtual(v.w.dir);
         if(newExt || expired || recheck) v.state = 0;             // 撤销（Ei 已在布防时记已用）
      }
   }
   if(v.state == 2)
   {
      bool stopped = (v.w.dir > 0) ? (lo <= v.w.S) : (hi >= v.w.S);
      bool tpHit = (v.w.dir > 0) ? (hi >= v.tp) : (lo <= v.tp);
      if(stopped)
      {
         Wave_MarkLowExhaustedEx(v.w.startTime, v.w.dir, true);
         v.state = 0;
      }
      else if(tpHit)
      {
         Wave_MarkLowExhaustedEx(v.w.startTime, v.w.dir, false);
         v.state = 0;
      }
      if(v.state == 0) return false;            // 与实盘一致：波段结束的那根不再布防，下一根再扫描
   }
   if(v.state != 0) return false;
   //--- 扫描：与实盘新 K 线相同的评估函数
   string why = "";
   if(!pure)
   {
      int dk = Tz_DayKey(tNext);
      if(dk != v.day) { v.day = dk; v.wavesToday = 0; }
      if(!Guard_SessionOKAt(tNext, why)) return false;
      if(!Guard_NewsOKAt(tNext, why)) return false;
   }
   SWave cand;
   ZeroMemory(cand);
   int dirMode = pure ? (int)DIR_BOTH : (int)InpDirMode;
   if(Scan_EvaluateCore(g_ind[0], g_ind[1], g_cfg, dirMode, cand, why) != 1) return false;
   int nv = 0;
   if(!pure)
   {
      if(v.wavesToday >= InpMaxWavesPerDay) return false;
      double lv = 0.0;
      if(!Size_Compute(cand, nv, lv, why)) return false;           // 重放中只做成本守卫与张数（g_inReplay）
   }
   cand.nPlanned = nv;
   cand.nMaxOrders = nv + 1;
   cand.armedTime = tNext;
   Wave_MarkHighUsed(cand.endTime, cand.dir);
   v.w = cand;
   v.state = 1;
   v.armIdx = i;
   v.wavesToday++;
   v.armedTotal++;
   return true;
}

// 对一段已收盘 K 线（旧 → 新）做重放：逐根喂入两套指标，过了预热期的每一根都当作「当时的 bar1」走一步虚拟状态机。
// arms[] 返回发生虚拟布防的序号（自测 S15 用）
void Replay_Run(const MqlRates &rates[], const int got, const bool withSignals, const bool pure, const int ps,
                const int maxWait, SVirt &v, int &arms[])
{
   ZeroMemory(v);
   ArrayResize(arms, 0);
   bool prevReplay = g_inReplay;
   g_inReplay = true;
   for(int i = 0; i < got; i++)
   {
      Ind_FeedBar(g_ind[0], rates[i].time, rates[i].open, rates[i].high, rates[i].low, rates[i].close);
      Ind_FeedBar(g_ind[1], rates[i].time, rates[i].open, rates[i].high, rates[i].low, rates[i].close);
      if(!withSignals) continue;
      if(i < g_cfg.warmup) continue;
      if(Replay_Step(v, i, rates[i].time, rates[i].high, rates[i].low, ps, maxWait, pure))
      {
         int na = ArraySize(arms);
         ArrayResize(arms, na + 1, 16);
         arms[na] = i;
      }
   }
   g_inReplay = prevReplay;
}

// 重放核心：取最近 Scan_EffLookback() 根已收盘 K 线，从最老一根起逐根喂入指标（withSignals=true 时同时跑虚拟状态机）。
// 结束时若虚拟状态是「已布防、无成交、仍有效」，把该波段放进 g_replayWave，由第一个 tick 复核后实际挂出。
bool Scan_ReplayCore(const bool withSignals)
{
   g_indReady = false;
   g_replayPending = false;
   int need = Scan_EffLookback();
   MqlRates rates[];
   int got = CopyRates(_Symbol, InpTimeframe, 1, need, rates);     // 从 shift 1 起：只取已收盘；数组旧 → 新
   int minBars = g_cfg.warmup + 2 * g_cfg.N;
   if(got < minBars)
   {
      Log_Write(LOG_ERROR, "INIT", "历史 K 线不足: 取得 " + Util_I(got) + " 根, 至少需要 " + Util_I(minBars) + " 根（预热 " + Util_I(g_cfg.warmup) + " + 2N）");
      return false;
   }
   Ind_Reset(g_ind[0], false);
   Ind_Reset(g_ind[1], true);
   Log_Write(LOG_INFO, "INIT", "指标播种起点 " + Util_T(rates[0].time) + "，共 " + Util_I(got) + " 根已收盘 K 线；预热 " + Util_I(g_cfg.warmup) + " 根内不产生信号");
   SVirt v;
   ZeroMemory(v);
   int arms[];
   Replay_Run(rates, got, withSignals, false, PeriodSeconds(InpTimeframe), Scan_EffMaxWait(), v, arms);
   g_indReady = true;
   if(withSignals)
   {
      Log_Write(LOG_INFO, "INIT", "历史重放完成: 虚拟布防 " + Util_I(v.armedTotal) + " 次, 结束状态=" + ((v.state == 0) ? "扫描" : ((v.state == 1) ? "已布防未成交" : "已成交过(不补单)")) +
                " 已用高点 " + Util_I(ArraySize(g_usedEi)) + " 个");
      if(v.state == 1)
      {
         g_replayWave = v.w;
         g_replayPending = true;
         g_replayBarTime = iTime(_Symbol, InpTimeframe, 0);
         Log_Write(LOG_INFO, "INIT", "重放结束时有一个仍有效、尚无成交的已布防波段: " + Util_DirName(v.w.dir) + " L=" + Util_P(v.w.L) + " H=" + Util_P(v.w.H) +
                   " E1=" + Util_P(v.w.E1) + " S=" + Util_P(v.w.S) + "，将在第一个 tick 复核守卫与手数后实际挂出");
      }
   }
   return true;
}

// 重放中的回调撤单判断（InpGateRecheck≥1；虚拟布防阶段没有成交）
bool Gate_RecheckVirtual(const int dir)
{
   if(g_cfg.stratMode != (int)STRAT_07B || g_cfg.recheck <= 0) return false;
   int idx = (dir > 0) ? 0 : 1;
   int kb = g_ind[idx].n - 1;
   if(kb < 0 || g_ind[idx].pdi[kb] == EMPTY_VALUE || g_ind[idx].mdi[kb] == EMPTY_VALUE) return false;
   double adx = (g_ind[idx].adx[kb] != EMPTY_VALUE) ? g_ind[idx].adx[kb] : 100.0;
   double slope = (g_ind[idx].slope[kb] != EMPTY_VALUE) ? g_ind[idx].slope[kb] : 0.0;
   return Gate_RecheckCancelPure(g_cfg.recheck, g_ind[idx].pdi[kb], g_ind[idx].mdi[kb], adx, slope, g_cfg.adxMin, false);
}

// OnInit：从最老一根逐根喂入指标并调用与 OnTick 新 K 线相同的扫描逻辑，虚拟挂单不实挂
void Scan_ReplayHistory()
{
   Scan_ReplayCore(true);
}

// 第一个 tick：把重放得到的「仍有效、未成交」波段实际挂出（守卫、手数、现价都按当前重新复核）。
// 被临时守卫挡住时撤回该高点的「已用」标记，让下一根新 K 线按正常路径重新评估
void Replay_CommitPending(const bool newBar)
{
   if(!g_replayPending) return;
   g_replayPending = false;
   SWave w = g_replayWave;
   ZeroMemory(g_replayWave);
   if(g_state != ST_SCAN || g_wave.valid) return;
   bool stale = newBar || (iTime(_Symbol, InpTimeframe, 0) != g_replayBarTime);
   string why = "";
   bool ok = false;
   if(stale) why = "重放之后已有新 K 线";
   else if(g_killed || g_haltedToday || g_haltedWeek || g_ddPaused || InpManualPause) why = "熔断或手动暂停";
   else if(!Guard_AllForArm(why)) ok = false;
   else ok = Arm_Commit(w, why, true);
   if(!ok)
   {
      if(why != "LATE") Wave_UnmarkHighUsed(w.endTime, w.dir);
      Log_Write(LOG_INFO, "INIT", "重放得到的波段未实际挂出: " + why + (why != "LATE" ? "（下一根新 K 线重新评估）" : ""));
      Store_SaveAll();
   }
}

//+------------------------------------------------------------------+
//| 重启恢复（第 8.8 / 10.3 节）                                     |
//+------------------------------------------------------------------+
// 用当前持仓+挂单与 GV 里的波段交叉校验；不一致或 GV 丢失但有持仓 → safe-mode（只管理现有持仓）
void Store_Recover(const bool hadState)
{
   ulong pos[], ords[];
   int np = Pos_Collect(pos);
   int no = Ord_Collect(ords);
   bool waveLive = hadState && g_wave.valid && (g_state == ST_ARMED || g_state == ST_IN_POSITION);
   if(np == 0 && no == 0)
   {
      if(waveLive)
      {
         if(g_wave.entered)
         {
            Log_Write(LOG_INFO, "RECOVER", "GV 记录有持仓中的波段，但账户里已没有持仓和挂单：离线期间已平仓");
            g_state = ST_IN_POSITION;
            Exit_OnPositionsGone();
         }
         else if(g_pendPulled)
         {
            Log_Write(LOG_INFO, "RECOVER", "恢复已布防波段（挂单因过滤窗口已撤下，等待窗口结束后重挂）id=" + Util_I((long)g_wave.id));
         }
         else
         {
            Log_Write(LOG_INFO, "RECOVER", "GV 记录有已布防波段，但挂单已不存在：结束该波段");
            Wave_End(END_MANUAL, "pendings missing on restart");
         }
      }
      else if(hadState && g_state != ST_SCAN)
      {
         ZeroMemory(g_wave);
         Lv_Reset();
         g_state = ST_SCAN;
      }
      return;
   }
   //--- 交叉校验：方向一致、SL≈整组止损（或更紧）、挂单都在登记里
   bool consistent = waveLive;
   double tol = g_tickSize * 0.5;
   int nBuy = 0, nSell = 0;
   double sumVol = 0.0, loosestSL = 0.0, maxVol = 0.0;
   datetime firstTime = 0;
   bool anySL = false, anyNoSL = false;
   for(int i = 0; i < np; i++)
   {
      if(!PositionSelectByTicket(pos[i])) continue;
      bool isBuy = ((ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY);
      double sl = PositionGetDouble(POSITION_SL);
      double v = PositionGetDouble(POSITION_VOLUME);
      datetime pt = (datetime)PositionGetInteger(POSITION_TIME);
      if(isBuy) nBuy++;
      else nSell++;
      sumVol += v;
      if(v > maxVol) maxVol = v;
      if(firstTime == 0 || pt < firstTime) firstTime = pt;
      if(sl > 0.0)
      {
         if(!anySL) loosestSL = sl;
         else if(isBuy && sl < loosestSL) loosestSL = sl;
         else if(!isBuy && sl > loosestSL) loosestSL = sl;
         anySL = true;
      }
      else anyNoSL = true;
      if(waveLive)
      {
         if((isBuy && g_wave.dir < 0) || (!isBuy && g_wave.dir > 0)) consistent = false;
         if(sl > 0.0 && g_groupSL > 0.0)
         {
            bool looser = isBuy ? (sl < g_groupSL - tol) : (sl > g_groupSL + tol);
            if(looser) consistent = false;
         }
      }
   }
   if(waveLive)
   {
      for(int j = 0; j < no; j++)
      {
         bool tracked = false;
         for(int k = 0; k < TP37_MAX_LEVELS; k++)
         {
            if(g_wave.pendingTickets[k] == ords[j]) { tracked = true; break; }
         }
         if(!tracked) consistent = false;
      }
      if(np > 0 && !g_wave.entered && !Lv_HasPending()) consistent = false;
   }
   if(consistent)
   {
      if(np > 0 || g_wave.filledCount > 0) g_state = ST_IN_POSITION;
      else g_state = ST_ARMED;
      if(g_groupSL <= 0.0) g_groupSL = g_wave.S;
      Log_Write(LOG_INFO, "RECOVER", "从 GV 恢复波段 id=" + Util_I((long)g_wave.id) + " 状态=" + EnumToString(g_state) + " 持仓 " + Util_I(np) + " 挂单 " + Util_I(no) +
                " S=" + Util_P(g_wave.S) + " 已成交张数=" + Util_I(g_wave.filledCount));
      return;
   }
   //--- safe-mode：GV 丢失或与持仓不一致。只管理现有持仓，禁止加仓和重挂；缺 SL 则补，补不上则平仓
   Log_Warn("RECOVER", "GV 状态丢失或与持仓/挂单不一致，进入 safe-mode：只管理现有持仓，不加仓、不重挂");
   ZeroMemory(g_wave);
   Lv_Reset();
   g_pendPulled = false;
   if(no > 0) Arm_CancelPendings("safe-mode 撤销残留挂单");
   if(np == 0)
   {
      g_state = ST_SCAN;
      Store_SaveAll();
      return;
   }
   if(nBuy > 0 && nSell > 0)
   {
      // 同一魔术号出现多空两个方向：不是本 EA 的正常状态，无法当作一个波段管理 → 整组平仓
      Log_Write(LOG_ERROR, "RECOVER", "本 EA 魔术号下同时有多单与空单，状态异常，整组平仓");
      g_wave.valid = true;
      g_wave.safeMode = true;
      g_wave.id = g_nextWaveId;
      g_nextWaveId++;
      g_wave.armedTime = firstTime;
      g_state = ST_IN_POSITION;
      Exit_CloseAll(END_SYNC_FAIL, "mixed directions on restart");
      return;
   }
   g_wave.valid = true;
   g_wave.safeMode = true;
   g_wave.id = g_nextWaveId;
   g_nextWaveId++;
   g_wave.dir = (nBuy > 0) ? 1 : -1;
   g_wave.S = loosestSL;                        // 以持仓为准：取最宽的现有 SL 作为整组止损（不会放宽任何一张）
   g_wave.lot = maxVol;
   g_wave.entered = true;
   g_wave.filledCount = np;
   g_wave.filledVolume = sumVol;
   g_wave.nPlanned = np - 1;
   g_wave.nMaxOrders = np;                      // 已有张数即上限
   g_wave.armedTime = firstTime;
   g_groupSL = loosestSL;
   g_groupTP = 0.0;
   g_recheckDone = true;
   g_firstFillTime = firstTime;
   for(int m = 0; m < np && m < TP37_MAX_LEVELS; m++)
   {
      g_lvState[m] = LV_FILLED;
      g_lvVol[m] = sumVol / (double)np;
   }
   g_state = ST_IN_POSITION;
   if(!anySL)
   {
      // 没有任何一张带 SL，也没有可用的波段几何：补不上 → 平仓
      Log_Write(LOG_ERROR, "RECOVER", "持仓没有 SL 且无法确定止损价，整组平仓");
      Exit_CloseAll(END_SYNC_FAIL, "no stop on restart");
      return;
   }
   if(anyNoSL) Log_Warn("RECOVER", "部分持仓缺 SL，将补为 " + Util_P(loosestSL));
   Store_SaveAll();
   Log_Write(LOG_INFO, "RECOVER", "safe-mode 采纳持仓 " + Util_I(np) + " 张 方向=" + Util_DirName(g_wave.dir) + " 总手数=" + Util_Lot(sumVol) + " 整组止损=" + Util_P(loosestSL));
}

// 重启后复核已布防波段的作废条件：停机期间的已收盘 K 线里出现新极值 / 破起点 / 收盘到止损位 / 等待超时 → 结束该波段
void Recover_RevalidateArmed()
{
   if(g_state != ST_ARMED || !g_wave.valid || g_wave.safeMode || g_wave.filledCount > 0) return;
   int dir = g_wave.dir;
   for(int k = g_ind[0].n - 1; k >= 0; k--)
   {
      if(g_ind[0].t[k] < g_wave.armedTime) break;                  // 只看布防之后收盘的 K 线
      double hi = g_ind[0].h[k], lo = g_ind[0].l[k], cl = g_ind[0].c[k];
      bool newExt = (dir > 0) ? (hi > g_wave.H + TP37_EPS) : (lo < g_wave.L - TP37_EPS);
      if(newExt)
      {
         Log_Write(LOG_INFO, "RECOVER", "停机期间已创出新极值，撤销已布防波段");
         Exit_CloseAll(END_NEW_EXTREME, "new extreme while offline");
         return;
      }
      bool broke = (dir > 0) ? (lo < g_wave.L - TP37_EPS || cl <= g_wave.S) : (hi > g_wave.H + TP37_EPS || cl >= g_wave.S);
      if(broke)
      {
         Log_Write(LOG_INFO, "RECOVER", "停机期间价格已破起点或收盘到止损位，撤销已布防波段");
         Exit_CloseAll(END_GAP_PAST_STOP, "past stop while offline");
         return;
      }
   }
   int waited = iBarShift(_Symbol, InpTimeframe, g_wave.armedTime, false);
   if(waited >= Scan_EffMaxWait())
   {
      Log_Write(LOG_INFO, "RECOVER", "已布防波段等待 " + Util_I(waited) + " 根，超时撤销");
      Exit_CloseAll(END_EXPIRED, "expired while offline");
   }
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

// 成交箭头
void Draw_Arrow(const SWave &w, const int k, const double price)
{
   if(!g_drawEnabled) return;
   string name = Draw_Prefix(w.id) + "FILL_" + IntegerToString(k);
   ENUM_OBJECT ot = (w.dir > 0) ? OBJ_ARROW_BUY : OBJ_ARROW_SELL;
   if(ObjectFind(0, name) < 0) ObjectCreate(0, name, ot, 0, TimeCurrent(), price);
   ObjectSetInteger(0, name, OBJPROP_COLOR, InpColorEntry);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
}

// 当前波段：波段连线、E1 线（37%）、S 线（45%）、各 E_k 挂单虚线、止盈虚线
void Draw_Wave(const SWave &w)
{
   if(!g_drawEnabled || !w.valid || w.safeMode) return;
   string pre = Draw_Prefix(w.id);
   int ps = PeriodSeconds(InpTimeframe);
   double p0 = (w.dir > 0) ? w.L : w.H;
   double p1 = (w.dir > 0) ? w.H : w.L;
   Draw_Line(pre + "SWING", w.startTime, p0, w.endTime, p1, InpColorSwing, 2, STYLE_SOLID, false,
             "W" + IntegerToString((long)w.id) + " " + Util_DirName(w.dir) + " A=" + Util_P(w.A));
   datetime te = (datetime)(w.endTime + ps);
   string et = Util_D(InpEntryRetracePct, 0) + "% 入场 " + Util_P(w.E1);
   Draw_Line(pre + "ENTRY", w.endTime, w.E1, te, w.E1, InpColorEntry, 1, STYLE_SOLID, true, et);
   Draw_Text(pre + "ENTRYTXT", w.endTime, w.E1, et, InpColorEntry);
   string st = "统一止损 " + Util_P(w.S);
   Draw_Line(pre + "STOP", w.endTime, w.S, te, w.S, InpColorStop, 1, STYLE_SOLID, true, st);
   Draw_Text(pre + "STOPTXT", w.endTime, w.S, st, InpColorStop);
   for(int k = 1; k <= w.nPlanned && k < TP37_MAX_LEVELS; k++)
   {
      double lvl = Wave_Level(w, k);
      Draw_Line(pre + "ADD_" + IntegerToString(k), w.endTime, lvl, te, lvl, InpColorEntry, 1, STYLE_DOT, true, "加仓价位 " + IntegerToString(k) + " " + Util_P(lvl));
   }
   if(g_groupTP > 0.0) Draw_Line(pre + "TP", w.endTime, g_groupTP, te, g_groupTP, clrOrange, 1, STYLE_DASH, true, "止盈 " + Util_P(g_groupTP));
}

// 波段结束：该波段的线改灰、截断射线、标注结束原因；只保留最近 20 个波段的对象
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
         if(name != pre + "SWING" && StringFind(name, "TXT") < 0 && StringFind(name, "FILL_") < 0)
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
   double py = (w.S > 0.0) ? w.S : w.E1;
   if(py > 0.0) Draw_Text(pre + "ENDTXT", tNow, py, "W" + IntegerToString((long)w.id) + " " + EnumToString(r), clrGray);
}

// Comment() 状态面板：状态、波段、回调%、预算/实际亏损、熔断状态、变体、纽约时间
void Draw_Panel()
{
   if(!g_panelEnabled) return;
   MqlDateTime ny;
   ZeroMemory(ny);
   Tz_NewYorkParts(TimeCurrent(), ny);
   string s = "TrendPullback37 v1.2  " + _Symbol + "  " + EnumToString(InpTimeframe) + "  模式 " + ((g_cfg.stratMode == (int)STRAT_07B) ? "07B 四指标" : "07 大波段") +
              "  变体 " + (InpAddOnEnabled ? "A（仅限回测/模拟）" : "B") + "\n";
   s += "仅用于策略测试器与模拟盘（07b/07 回测未通过）\n";
   s += "纽约时间 " + Util_I(ny.year) + "." + Util_I(ny.mon) + "." + Util_I(ny.day) + " " + Util_I(ny.hour) + ":" + ((ny.min < 10) ? "0" : "") + Util_I(ny.min) +
        "  交易日 " + Util_I(g_dayKey) + "\n";
   s += "状态: " + EnumToString(g_state);
   if(g_killed)      s += "  [永久停机: 回撤下线]";
   if(g_haltedToday) s += "  [当日停止]";
   if(g_haltedWeek)  s += "  [本周停止]";
   if(g_ddPaused)    s += "  [回撤暂停]";
   if(InpManualPause) s += "  [手动暂停]";
   if(g_closing)     s += "  [整组平仓中]";
   if(g_lockLost)    s += "  [实例锁丢失]";
   if(!g_isTester && g_tzState != 1) s += "  [时区自检未通过]";
   s += "\n";
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(g_wave.valid)
   {
      s += "波段 W" + IntegerToString((long)g_wave.id) + " " + Util_DirName(g_wave.dir);
      if(!g_wave.safeMode)
      {
         s += "  L " + Util_P(g_wave.L) + "  H " + Util_P(g_wave.H) + "  A " + Util_P(g_wave.A) + "\n";
         s += "E1 " + Util_P(g_wave.E1) + "  S " + Util_P(g_wave.S) + "  D " + Util_D(g_wave.D, 2) + "  TP " + Util_P(g_groupTP);
         if(g_tickValid) s += "  当前回调 " + Util_D(Wave_RetracePct(g_wave.dir, g_wave.L, g_wave.H, (g_wave.dir > 0) ? g_tick.bid : g_tick.ask), 1) + "%";
         s += "\n";
         s += "ADX " + Util_D(g_wave.adxG, 1) + "  +DI " + Util_D(g_wave.pdiG, 1) + "  -DI " + Util_D(g_wave.mdiG, 1) + "  A/ATR " + Util_D(g_wave.multEi, 2) +
              "  ER " + Util_D(g_wave.erG, 2) + "  斜率 " + Util_D(g_wave.slopeG, 3) + "（布防时冻结）\n";
         s += "计划 " + Util_I(g_wave.nMaxOrders) + " 张 × " + Util_Lot(g_wave.lot) + "  预算亏损 " + Util_D(g_wave.budgetLoss, 2) + "  压力亏损 " + Util_D(g_wave.stressLoss, 2) + "\n";
      }
      else s += "  (safe-mode: 采纳持仓, 无波段几何)  整组止损 " + Util_P(g_groupSL) + "\n";
   }
   else s += "波段: 无\n";
   s += "已成交 " + Util_I(g_wave.valid ? g_wave.filledCount : 0) + " 张  持仓 " + Util_I(cnt) + "  总手数 " + Util_Lot(vol) + "  均价 " + Util_P(avg) + "  浮动盈亏 " + Util_D(fl, 2) + "\n";
   double eq = AccountInfoDouble(ACCOUNT_EQUITY);
   double dayPct = (g_dayStartEquity > 0.0) ? ((eq - g_dayStartEquity) / g_dayStartEquity * 100.0) : 0.0;
   double weekPct = (g_weekStartEquity > 0.0) ? ((eq - g_weekStartEquity) / g_weekStartEquity * 100.0) : 0.0;
   double dd = (g_peakEquity > 0.0) ? ((g_peakEquity - eq) / g_peakEquity * 100.0) : 0.0;
   s += "今日 " + Util_D(dayPct, 2) + "%  本周 " + Util_D(weekPct, 2) + "%  回撤 " + Util_D(dd, 2) + "%  连亏 " + Util_I(g_consecLosses) + "  今日布防 " + Util_I(g_wavesToday) + "/" + Util_I(InpMaxWavesPerDay) + "\n";
   s += "最近一次结束原因: " + EnumToString(g_lastEndReason) + "\n";
   Comment(s);
}

// 删除 TP37_ 前缀对象
void Draw_Clear()
{
   ObjectsDeleteAll(0, "TP37_");
}

//+------------------------------------------------------------------+
//| SelfTest：第 13 节自测向量 S1–S31（InpRunSelfTest=true）         |
//| 纯函数，不依赖终端行情。期望值取自架构文档第 13 节；             |
//| S17–S26 的数值另由独立的 Python 参考实现复算过（非终端内置指标）|
//+------------------------------------------------------------------+
bool ST_Near(const double a, const double b, const double tol)
{
   return (MathAbs(a - b) <= tol);
}

// 容差 1e-9（相对；数值很小时用绝对 1e-9）
bool ST_Rel(const double a, const double b)
{
   double tol = 1e-9 * MathMax(1.0, MathAbs(b));
   return (MathAbs(a - b) <= tol);
}

void ST_Report(const string name, const bool cond, const string detail, int &passed, int &total)
{
   total++;
   if(cond)
   {
      passed++;
      Log_Write(LOG_DEBUG, "SELFTEST", name + " PASS");
   }
   else Log_Write(LOG_ERROR, "SELFTEST", name + " FAIL: " + detail);
}

// 第 13.2 节测试序列（弧度）
void ST_Bar(const int k, double &c, double &h, double &l)
{
   double x = (double)k;
   c = 2000.0 + 0.8 * x + 6.0 * MathSin(0.9 * x);
   h = c + 2.0 + 1.0 * MathAbs(MathSin(1.7 * x));
   l = c - 2.0 - 1.0 * MathAbs(MathCos(1.3 * x));
}

datetime ST_Time(const int k)
{
   return (datetime)(1767225600 + (long)k * 3600);                 // 2026.01.01 00:00 起每小时一根（仅作序号用）
}

// 把测试序列的第 from..to 根喂入 I（周期固定 14/14/50/10）。negate=true 时喂入取负后的序列（h'=−l, l'=−h, c'=−c）
void ST_FeedSeries(SInd &I, const int from, const int to, const bool negate)
{
   for(int k = from; k <= to; k++)
   {
      double c = 0.0, h = 0.0, l = 0.0;
      ST_Bar(k, c, h, l);
      if(negate) Ind_FeedCore(I, ST_Time(k), -c, -l, -h, -c, 14, 14, 50, 10);
      else       Ind_FeedCore(I, ST_Time(k), c, h, l, c, 14, 14, 50, 10);
   }
}

// 两套指标数组逐点完全相等（含空值位置）
bool ST_IndEqual(const SInd &A, const SInd &B)
{
   if(A.n != B.n) return false;
   for(int k = 0; k < A.n; k++)
   {
      if(A.h[k] != B.h[k] || A.l[k] != B.l[k] || A.c[k] != B.c[k]) return false;
      if(A.tr[k] != B.tr[k] || A.atr[k] != B.atr[k] || A.pdi[k] != B.pdi[k] || A.mdi[k] != B.mdi[k]) return false;
      if(A.adx[k] != B.adx[k] || A.ema[k] != B.ema[k] || A.slope[k] != B.slope[k]) return false;
   }
   return true;
}

// 07B 测试用阈值快照（不读取任何 input）
void ST_Cfg(SScanCfg &cfg, const double adxMin, const double multMin)
{
   ZeroMemory(cfg);
   cfg.stratMode = (int)STRAT_07B;
   cfg.swingMode = (int)SWING_NBAR;
   cfg.N = 12;
   cfg.minBars = 5;
   cfg.warmup = 60;
   cfg.fractalBars = 3;
   cfg.zzMult = 1.5;
   cfg.pAtr = 14;
   cfg.pAdx = 14;
   cfg.pMa = 50;
   cfg.sb = 10;
   cfg.gateAt = 0;
   cfg.erWin = 0;
   cfg.recheck = 0;
   cfg.adxMin = adxMin;
   cfg.multMin = multMin;
   cfg.erMin = 0.40;
   cfg.slopeMin = 0.08;
   cfg.pbStartATR = 0.5;
   cfg.entryPct = 37.0;
   cfg.stopPct = 45.0;
   cfg.stopBuf = 0.0;
   cfg.lateMaxPct = 38.0;
   cfg.slVariant = (int)SL_FIXED_PCT;
   cfg.entryMode = (int)ENTRY_LIMIT;
   cfg.slDistATR = 1.5;
   cfg.slMaxRet = 78.6;
   cfg.gapMaxATR = 3.0;
   cfg.addStep = 5.0;
}

//--- S1–S4, S11, S28：几何、回调、止盈、止损变体
void ST_Geometry(int &passed, int &total)
{
   double E1 = 0.0, S = 0.0, D = 0.0, dp = 0.0;
   double atr = 200.0 / 7.0;
   bool ok = Wave_GeomPure(1, 3400.0, 3600.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, atr, 0.0, E1, S, D, dp);
   ST_Report("S1 多头几何", ok && ST_Near(E1, 3526.0, 1e-6) && ST_Near(S, 3510.0, 1e-6) && ST_Near(D, 16.0, 1e-6),
             "E1=" + Util_D(E1, 4) + " S=" + Util_D(S, 4) + " D=" + Util_D(D, 4), passed, total);
   ok = Wave_GeomPure(-1, 3400.0, 3600.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, atr, 0.0, E1, S, D, dp);
   ST_Report("S2 空头几何", ok && ST_Near(E1, 3474.0, 1e-6) && ST_Near(S, 3490.0, 1e-6) && ST_Near(D, 16.0, 1e-6),
             "E1=" + Util_D(E1, 4) + " S=" + Util_D(S, 4) + " D=" + Util_D(D, 4), passed, total);
   double r1 = Wave_RetracePct(1, 3400.0, 3600.0, 3526.0);
   double r2 = Wave_RetracePct(1, 3400.0, 3600.0, 3510.0);
   double r3 = Wave_RetracePct(1, 3400.0, 3600.0, 3600.0);
   ST_Report("S3 回调公式", ST_Near(r1, 37.0, 1e-6) && ST_Near(r2, 45.0, 1e-6) && ST_Near(r3, 0.0, 1e-6),
             Util_D(r1, 4) + " / " + Util_D(r2, 4) + " / " + Util_D(r3, 4), passed, total);
   int nmax = Size_NMaxPure(16.0, 1.0, 5.0);
   ST_Report("S4 Size_NMax", nmax == 3, "n_max=" + Util_I(nmax), passed, total);
   //--- S11 止盈
   double t1 = 0.0, t2 = 0.0, t3 = 0.0, t4 = 0.0, t5 = 0.0;
   bool b1 = Exit_CalcTPPure((int)TP_FIXED_PIPS, 1, 3518.5, 3510.0, 3400.0, 3600.0, 200.0, 0.10, 1.5, 1.272, 0.0, t1);
   bool b2 = Exit_CalcTPPure((int)TP_R_MULTIPLE, 1, 3518.5, 3510.0, 3400.0, 3600.0, 200.0, 0.10, 1.5, 1.272, 0.0, t2);
   bool b3 = Exit_CalcTPPure((int)TP_SWING_EXTREME, 1, 3518.5, 3510.0, 3400.0, 3600.0, 200.0, 0.10, 1.5, 1.272, 0.0, t3);
   bool b4 = Exit_CalcTPPure((int)TP_FIB, 1, 3518.5, 3510.0, 3400.0, 3600.0, 200.0, 0.10, 1.5, 1.272, 0.0, t4);
   bool b5 = Exit_CalcTPPure((int)TP_NONE, 1, 3518.5, 3510.0, 3400.0, 3600.0, 200.0, 0.10, 1.5, 1.272, 0.0, t5);
   ST_Report("S11 止盈价", b1 && b2 && b3 && b4 && !b5 && ST_Near(t1, 3538.50, 1e-6) && ST_Near(t2, 3531.25, 1e-6) && ST_Near(t3, 3600.0, 1e-6) &&
             ST_Near(t4, 3654.40, 1e-6),
             Util_D(t1, 2) + " / " + Util_D(t2, 2) + " / " + Util_D(t3, 2) + " / " + Util_D(t4, 2), passed, total);
   //--- S28 止损变体 SL_ATR
   bool a1 = Wave_GeomPure(1, 2000.0, 2100.0, 37.0, 45.0, (int)SL_ATR, 1.5, 78.6, 10.0, 0.0, E1, S, D, dp);
   bool c1 = a1 && ST_Near(E1, 2063.0, 1e-6) && ST_Near(S, 2048.0, 1e-6) && ST_Near(dp, 52.0, 1e-6);
   bool a2 = Wave_GeomPure(1, 2060.0, 2100.0, 37.0, 45.0, (int)SL_ATR, 1.5, 78.6, 10.0, 0.0, E1, S, D, dp);
   bool c2 = a2 && ST_Near(dp, 74.5, 1e-6) && ST_Near(D, 15.0, 1e-6);
   bool a3 = Wave_GeomPure(1, 2070.0, 2100.0, 37.0, 45.0, (int)SL_ATR, 1.5, 78.6, 10.0, 0.0, E1, S, D, dp);
   bool c3 = (!a3) && ST_Near(dp, 87.0, 1e-6);                     // 0.87 > 0.786 → 放弃（END_SL_TOO_FAR）
   bool a4 = Wave_GeomPure(1, 2000.0, 2100.0, 37.0, 45.0, (int)SL_ATR, 1.5, 78.6, 3.0, 0.0, E1, S, D, dp);
   bool c4 = a4 && ST_Near(S, 2055.0, 1e-6);
   bool a5 = Wave_GeomPure(1, 2000.0, 2100.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, 10.0, 0.0, E1, S, D, dp);
   bool c5 = a5 && ST_Near(S, 2055.0, 1e-6);
   ST_Report("S28 止损变体 SL_ATR", c1 && c2 && c3 && c4 && c5,
             Util_B(c1) + Util_B(c2) + Util_B(c3) + Util_B(c4) + Util_B(c5), passed, total);
}

//--- S5–S10, S16：亏损单位、手数、封顶校验
void ST_Sizing(int &passed, int &total)
{
   double atr = 200.0 / 7.0;
   double lu0 = Size_LossUnitPure(1, 3526.0, 3510.0, 5.0, 0, atr, 0.0, false, 0.60, 0.50, 0.25, 0.0, 1.9);
   ST_Report("S5 lossunit 变体B n=0", ST_Near(lu0, 24.2429, 0.02), Util_D(lu0, 4), passed, total);
   double lu2 = Size_LossUnitPure(1, 3526.0, 3510.0, 5.0, 2, atr, 0.0, false, 0.60, 0.50, 0.25, 0.0, 1.9);
   ST_Report("S6 lossunit 变体A n=2", ST_Near(lu2, 57.7286, 0.02), Util_D(lu2, 4), passed, total);
   int n = 0;
   double lots = 0.0, budget = 0.0, stress = 0.0, le = 0.0, lc = 0.0, ls = 0.0;
   string why = "";
   bool ok = Size_ComputePure(1, 3526.0, 3510.0, 5.0, atr, 10000.0, (int)LOT_EQUITY_STEP, 1000.0, 0.0, 2.0, 50.0, 200.0, 0, 0,
                              0.60, 0.50, 0.25, 0.0, 1.9, 100.0, 0.01, 0.01, 100.0, n, lots, budget, stress, le, lc, ls, why);
   ST_Report("S7 封顶取小（0.02 不是 0.10）", ok && n == 0 && ST_Near(lots, 0.02, 1e-9) && ST_Near(budget, 48.49, 0.02) && ST_Near(le, 0.10, 1e-9),
             "lots=" + Util_D(lots, 2) + " budget=" + Util_D(budget, 2) + " lots_eq=" + Util_D(le, 2), passed, total);
   ok = Size_ComputePure(1, 3526.0, 3510.0, 5.0, atr, 10000.0, (int)LOT_EQUITY_STEP, 1000.0, 0.0, 2.0, 50.0, 200.0, 2, 0,
                         0.60, 0.50, 0.25, 0.0, 1.9, 100.0, 0.01, 0.01, 100.0, n, lots, budget, stress, le, lc, ls, why);
   ST_Report("S8 加仓开启 n=1（不是 2）", ok && n == 1 && ST_Near(lots, 0.01, 1e-9) && ST_Near(budget, 43.49, 0.02),
             "n=" + Util_I(n) + " lots=" + Util_D(lots, 2) + " budget=" + Util_D(budget, 2), passed, total);
   double nd1 = Size_NormalizeDownPure(0.005, 0.01, 0.01);
   double nd2 = Size_NormalizeDownPure(0.019, 0.01, 0.01);
   bool ok9 = Size_ComputePure(1, 3526.0, 3510.0, 5.0, atr, 50.0, (int)LOT_EQUITY_STEP, 100.0, 0.0, 2.0, 0.25, 1.0, 0, 0,
                               0.60, 0.50, 0.25, 0.0, 1.9, 100.0, 0.01, 0.01, 100.0, n, lots, budget, stress, le, lc, ls, why);
   bool ok9b = Size_ComputePure(1, 3526.0, 3510.0, 5.0, atr, 100.0, (int)LOT_EQUITY_STEP, 100.0, 0.0, 2.0, 0.5, 2.0, 0, 0,
                                0.60, 0.50, 0.25, 0.0, 1.9, 100.0, 0.01, 0.01, 100.0, n, lots, budget, stress, le, lc, ls, why);
   ST_Report("S9 不上夹最小手数", ST_Near(nd1, 0.0, 1e-12) && ST_Near(nd2, 0.01, 1e-9) && !ok9 && !ok9b,
             "norm(0.005)=" + Util_D(nd1, 3) + " norm(0.019)=" + Util_D(nd2, 3) + " eq50=" + Util_B(ok9) + " eq100=" + Util_B(ok9b), passed, total);
   double lus = Size_LossUnitPure(1, 3526.0, 3510.0, 5.0, 0, atr, 0.0, true, 0.60, 0.50, 0.25, 0.0, 1.9);
   ST_Report("S10 压力 lossunit", ST_Near(lus, 71.39, 0.05), Util_D(lus, 4), passed, total);
   ST_Report("S16 封顶不可关闭", !Val_WaveRiskPct(0.0) && !Val_WaveRiskPct(1.5) && !Val_WaveRiskPct(-1.0) && !Val_WaveRiskPct(0.2) &&
             Val_WaveRiskPct(0.25) && Val_WaveRiskPct(0.5) && Val_WaveRiskPct(1.0), "Val_WaveRiskPct", passed, total);
}

//--- S12–S14：时区、新闻窗解析、HHMM
void ST_TzNews(int &passed, int &total)
{
   datetime us1 = Tz_MakeUtc(2026, 3, 8, 7);                        // 美国夏令开始：3 月第二个周日 07:00 UTC
   datetime us2 = Tz_MakeUtc(2026, 11, 1, 6);                       // 结束：11 月第一个周日 06:00 UTC
   bool d1 = Tz_IsUsDst(us1) && !Tz_IsUsDst((datetime)(us1 - 1)) && !Tz_IsUsDst(us2) && Tz_IsUsDst((datetime)(us2 - 1));
   datetime eu1 = Tz_MakeUtc(2026, 3, 29, 1);                       // 欧盟：3 月最后一个周日 01:00 UTC
   datetime eu2 = Tz_MakeUtc(2026, 10, 25, 1);
   bool d2 = Tz_IsEuDst(eu1) && !Tz_IsEuDst((datetime)(eu1 - 1)) && !Tz_IsEuDst(eu2) && Tz_IsEuDst((datetime)(eu2 - 1));
   bool d3 = (Tz_UtcToNewYork(Tz_MakeUtc(2026, 7, 1, 12)) == Tz_MakeUtc(2026, 7, 1, 8)) &&
             (Tz_UtcToNewYork(Tz_MakeUtc(2026, 1, 15, 12)) == Tz_MakeUtc(2026, 1, 15, 7));
   bool d4 = (Tz_ServerToUtcP(Tz_MakeUtc(2026, 7, 1, 15), 2, (int)DST_US) == Tz_MakeUtc(2026, 7, 1, 12)) &&
             (Tz_ServerToUtcP(Tz_MakeUtc(2026, 1, 15, 14), 2, (int)DST_US) == Tz_MakeUtc(2026, 1, 15, 12)) &&
             (Tz_ServerToUtcP(Tz_MakeUtc(2026, 7, 1, 14), 2, (int)DST_NONE) == Tz_MakeUtc(2026, 7, 1, 12)) &&
             (Tz_ServerToUtcP(Tz_MakeUtc(2026, 3, 20, 14), 2, (int)DST_EU) == Tz_MakeUtc(2026, 3, 20, 12)) &&
             (Tz_ServerToUtcP(Tz_MakeUtc(2026, 3, 20, 15), 2, (int)DST_US) == Tz_MakeUtc(2026, 3, 20, 12));
   ST_Report("S12 夏令时边界与时区换算", d1 && d2 && d3 && d4, Util_B(d1) + Util_B(d2) + Util_B(d3) + Util_B(d4), passed, total);
   datetime from[], to[];
   bool p1 = News_ParseManual("2026.12.11 15:25-15:45;2026.12.17 21:55-22:30", from, to);
   bool w1 = p1 && ArraySize(from) == 2 && ArraySize(to) == 2;
   if(w1)
   {
      w1 = (from[0] == (datetime)(Tz_MakeUtc(2026, 12, 11, 15) + 25 * 60)) && (to[0] == (datetime)(Tz_MakeUtc(2026, 12, 11, 15) + 45 * 60)) &&
           (from[1] == (datetime)(Tz_MakeUtc(2026, 12, 17, 21) + 55 * 60)) && (to[1] == (datetime)(Tz_MakeUtc(2026, 12, 17, 22) + 30 * 60));
   }
   bool p2 = News_ParseManual("abc", from, to);
   bool p3 = News_ParseManual("", from, to);
   bool p4 = News_ParseManual("2026.12.11 15:45-15:25", from, to);
   ST_Report("S13 新闻窗解析", w1 && !p2 && p3 && !p4, Util_B(w1) + Util_B(p2) + Util_B(p3) + Util_B(p4), passed, total);
   MqlDateTime a, b;
   ZeroMemory(a);
   ZeroMemory(b);
   a.hour = 15;
   a.min = 30;
   b.hour = 13;
   b.min = 0;
   int m1 = 0;
   bool h1 = (Tz_HHMM(a) == 1530) && (Tz_HHMM(b) == 1300) && (Tz_HHMM(a) > Tz_HHMM(b));
   bool h2 = Util_ValidHHMM(1530) && Util_ValidHHMM(0) && Util_ValidHHMM(2359) && !Util_ValidHHMM(1560) && !Util_ValidHHMM(2400) && !Util_ValidHHMM(-1);
   bool h3 = Util_ParseHHMM("15:30", m1) && m1 == 930;
   ST_Report("S14 HHMM 编码与比较", h1 && h2 && h3, Util_B(h1) + Util_B(h2) + Util_B(h3), passed, total);
}

//--- S17–S22, S25, S26 与一致性自测 ①②③：自写指标逐点对数
void ST_Indicators(int &passed, int &total)
{
   double c = 0.0, h = 0.0, l = 0.0;
   ST_Bar(0, c, h, l);
   bool s17 = ST_Rel(c, 2000.0);
   ST_Bar(1, c, h, l);
   s17 = s17 && ST_Rel(c, 2005.4999614577648) && ST_Rel(h, 2008.4916262682173) && ST_Rel(l, 2003.2324626291402);
   ST_Bar(27, c, h, l);
   s17 = s17 && ST_Rel(c, 2017.1613284895325);
   ST_Bar(40, c, h, l);
   s17 = s17 && ST_Rel(c, 2026.0493268793414);
   ST_Bar(99, c, h, l);
   s17 = s17 && ST_Rel(c, 2084.6402321522173) && ST_Rel(h, 2087.615072414075) && ST_Rel(l, 2081.645770949949);
   ST_Report("S17 测试序列", s17, "c[99]=" + DoubleToString(c, 10), passed, total);
   SInd I;
   Ind_Reset(I, false);
   ST_FeedSeries(I, 0, 99, false);
   //--- S18 ATR
   bool s18 = (I.n == 100) && (I.atr[13] == EMPTY_VALUE) && (I.atr[14] != EMPTY_VALUE) && ST_Rel(I.atr[27], 6.365920627311165) &&
              ST_Rel(I.atr[40], 6.380716214545422) && ST_Rel(I.atr[60], 6.401078906151205) && ST_Rel(I.atr[93], 6.4028669180141025) &&
              ST_Rel(I.atr[99], 6.430105498073642);
   ST_Report("S18 ATR14", s18, "ATR[27]=" + DoubleToString(I.atr[27], 12) + " ATR[99]=" + DoubleToString(I.atr[99], 12), passed, total);
   //--- S19 +DI / −DI / ADX
   bool s19 = (I.adx[26] == EMPTY_VALUE) && (I.adx[27] != EMPTY_VALUE) && (I.pdi[13] == EMPTY_VALUE) && (I.mdi[13] == EMPTY_VALUE) && (I.pdi[14] != EMPTY_VALUE);
   s19 = s19 && ST_Rel(I.pdi[27], 31.41488177121129) && ST_Rel(I.mdi[27], 23.877864930495946) && ST_Rel(I.adx[27], 20.379162358373915);
   s19 = s19 && ST_Rel(I.pdi[40], 29.545993469835842) && ST_Rel(I.mdi[40], 24.1346538972226) && ST_Rel(I.adx[40], 20.880100783920597);
   s19 = s19 && ST_Rel(I.pdi[60], 31.274371374517834) && ST_Rel(I.mdi[60], 22.28339369046549) && ST_Rel(I.adx[60], 24.00481644320372);
   s19 = s19 && ST_Rel(I.pdi[93], 35.78350846928854) && ST_Rel(I.mdi[93], 17.695268656546816) && ST_Rel(I.adx[93], 23.50029326425343);
   s19 = s19 && ST_Rel(I.pdi[99], 37.619633486028825) && ST_Rel(I.mdi[99], 18.829024101427365) && ST_Rel(I.adx[99], 22.417890522126573);
   ST_Report("S19 Wilder +DI/-DI/ADX", s19, "k=93: " + DoubleToString(I.pdi[93], 10) + " / " + DoubleToString(I.mdi[93], 10) + " / " + DoubleToString(I.adx[93], 10), passed, total);
   //--- S20 EMA50 与斜率
   bool s20 = (I.ema[48] == EMPTY_VALUE) && (I.ema[49] != EMPTY_VALUE) && (I.slope[58] == EMPTY_VALUE) && (I.slope[59] != EMPTY_VALUE);
   s20 = s20 && ST_Rel(I.ema[60], 2028.6795584960093) && ST_Rel(I.slope[60], 0.1260998458544688);
   s20 = s20 && ST_Rel(I.ema[93], 2055.062713595826) && ST_Rel(I.slope[93], 0.13232263070951766);
   s20 = s20 && ST_Rel(I.ema[99], 2059.6470830270086) && ST_Rel(I.slope[99], 0.12639494579012228);
   ST_Report("S20 EMA50 与斜率", s20, "EMA[99]=" + DoubleToString(I.ema[99], 10) + " slope[99]=" + DoubleToString(I.slope[99], 12), passed, total);
   //--- S21 ER
   double er1 = Ind_ERLeg(I, 60, 70);
   double er2 = Ind_ERLeg(I, 85, 99);
   ST_Report("S21 ER", ST_Rel(er1, 0.3598990501823274) && ST_Rel(er2, 0.23811278586146215), DoubleToString(er1, 12) + " / " + DoubleToString(er2, 12), passed, total);
   //--- S22 N 根高低点（N=12, kb=94）
   SPivot lp, hp;
   ZeroMemory(lp);
   ZeroMemory(hp);
   int np = Scan_PivotsNBar(I, 94, 12, lp, hp);
   int li = 94 - lp.shift + 1;
   int ei = 94 - hp.shift + 1;
   bool s22 = (np == 2) && (li == 83) && (ei == 93);
   if(s22)
   {
      double A = I.h[ei] - I.l[li];
      s22 = (ei - li == 10) && ST_Rel(A, 22.584034611570132) && ST_Rel(A / I.atr[ei], 3.5271753888920028) && ST_Rel(Ind_ERLeg(I, li, ei), 0.488175154346744) &&
            ST_Rel(lp.price, I.l[83]) && ST_Rel(hp.price, I.h[93]);
   }
   ST_Report("S22 N 根高低点", s22, "np=" + Util_I(np) + " Li=" + Util_I(li) + " Ei=" + Util_I(ei), passed, total);
   //--- S25 并列规则
   SInd T;
   Ind_Reset(T, false);
   double lo1[4] = {10.0, 8.0, 8.0, 9.0};
   double hi1[4] = {12.0, 11.0, 13.0, 12.0};
   for(int k = 0; k < 4; k++) Ind_FeedCore(T, ST_Time(k), (hi1[k] + lo1[k]) / 2.0, hi1[k], lo1[k], (hi1[k] + lo1[k]) / 2.0, 14, 14, 50, 10);
   int np1 = Scan_PivotsNBar(T, 3, 4, lp, hp);
   bool s25 = (np1 == 2) && (3 - lp.shift + 1 == 2) && (3 - hp.shift + 1 == 3);
   SInd T2;
   Ind_Reset(T2, false);
   double lo2[4] = {10.0, 8.0, 8.0, 7.0};
   for(int k2 = 0; k2 < 4; k2++) Ind_FeedCore(T2, ST_Time(k2), (hi1[k2] + lo2[k2]) / 2.0, hi1[k2], lo2[k2], (hi1[k2] + lo2[k2]) / 2.0, 14, 14, 50, 10);
   int np2 = Scan_PivotsNBar(T2, 3, 4, lp, hp);
   s25 = s25 && (np2 == 0);
   ST_Report("S25 并列取最近 / 最低点在 kb 无波段", s25, "np1=" + Util_I(np1) + " np2=" + Util_I(np2), passed, total);
   //--- S26 空头镜像：原序列喂入 mirror=true 的坐标
   SInd M;
   Ind_Reset(M, true);
   ST_FeedSeries(M, 0, 99, false);
   bool s26 = ST_Rel(M.pdi[93], 17.695268656546816) && ST_Rel(M.mdi[93], 35.78350846928854) && ST_Rel(M.adx[93], 23.50029326425343) &&
              ST_Rel(M.slope[93], -0.13232263070951766) && ST_Rel(M.pdi[99], 18.829024101427365) && ST_Rel(M.mdi[99], 37.619633486028825) &&
              ST_Rel(M.adx[99], 22.417890522126573) && ST_Rel(M.slope[99], -0.12639494579012228);
   int npM1 = Scan_PivotsNBar(M, 99, 12, lp, hp);                   // Li==kb → 无波段
   int npM2 = Scan_PivotsNBar(M, 94, 12, lp, hp);
   int liM = 94 - lp.shift + 1;
   int eiM = 94 - hp.shift + 1;
   SScanCfg cfg;
   ST_Cfg(cfg, 20.0, 3.0);
   SGate gt;
   Gate_Clear(gt);
   bool gm = Gate07BCore(M, liM, eiM, 94, cfg, gt);
   s26 = s26 && (npM1 == 0) && (npM2 == 2) && (liM == 93) && (eiM == 94) && !gm && (gt.failWhy == "NB");
   ST_Report("S26 空头镜像", s26, "npM1=" + Util_I(npM1) + " Li=" + Util_I(liM) + " Ei=" + Util_I(eiM) + " fail=" + gt.failWhy, passed, total);
   //--- 一致性 ②：一次性喂入 100 根 与 分两段（0..49，50..99）喂入逐点相等
   SInd I2;
   Ind_Reset(I2, false);
   ST_FeedSeries(I2, 0, 49, false);
   ST_FeedSeries(I2, 50, 99, false);
   ST_Report("C2 分段喂入与一次性喂入逐点相等", ST_IndEqual(I, I2), "arrays differ", passed, total);
   //--- 一致性 ③：原序列喂入空头坐标 与 取负序列的多头计算逐点相等
   SInd NG;
   Ind_Reset(NG, false);
   ST_FeedSeries(NG, 0, 99, true);
   ST_Report("C3 空头坐标 = 取负序列的多头计算", ST_IndEqual(M, NG), "arrays differ", passed, total);
   //--- Ind_Feed（文档签名）与 Ind_FeedCore 在相同周期下结果一致由 S15 覆盖
}

//--- S23, S24, S29, S31③：趋势判定、回调撤单、模式隔离
void ST_Gates(int &passed, int &total)
{
   SInd I;
   Ind_Reset(I, false);
   ST_FeedSeries(I, 0, 99, false);
   SScanCfg cfg;
   SGate g;
   Gate_Clear(g);
   //--- S23：kb=94, Li=83, Ei=93, g=Ei
   ST_Cfg(cfg, 25.0, 3.0);
   bool p1 = Gate07BCore(I, 83, 93, 94, cfg, g);
   bool s23 = !p1 && (g.failWhy == "ADX") && (g.g == 93) && ST_Rel(g.adx, 23.50029326425343) && ST_Rel(g.pdi, 35.78350846928854) &&
              ST_Rel(g.mdi, 17.695268656546816) && ST_Rel(g.slope, 0.13232263070951766) && ST_Rel(g.mult, 3.5271753888920028) && ST_Rel(g.er, 0.488175154346744);
   ST_Cfg(cfg, 20.0, 3.0);
   bool p2 = Gate07BCore(I, 83, 93, 94, cfg, g);
   s23 = s23 && p2 && (g.failWhy == "");
   ST_Cfg(cfg, 20.0, 4.0);
   bool p3 = Gate07BCore(I, 83, 93, 94, cfg, g);
   s23 = s23 && !p3 && (g.failWhy == "MULT");
   // 「4 选 3」不成立：只有 ADX 一项不过、其余三项全过也必须失败
   string fw = "";
   bool p4 = Gate07B_Eval(10, 23.5, 35.78, 17.70, 3.527, 0.488, 0.1323, 5, 25.0, 3.0, 0.40, 0.08, fw);
   s23 = s23 && !p4 && (fw == "ADX");
   bool p5 = Gate07B_Eval(10, 30.0, 17.0, 35.0, 3.527, 0.488, 0.1323, 5, 25.0, 3.0, 0.40, 0.08, fw);
   s23 = s23 && !p5 && (fw == "DI");
   bool p6 = Gate07B_Eval(10, 30.0, 35.0, 17.0, 3.527, 0.39, 0.1323, 5, 25.0, 3.0, 0.40, 0.08, fw);
   s23 = s23 && !p6 && (fw == "ER");
   bool p7 = Gate07B_Eval(10, 30.0, 35.0, 17.0, 3.527, 0.488, 0.07, 5, 25.0, 3.0, 0.40, 0.08, fw);
   s23 = s23 && !p7 && (fw == "SLOPE");
   bool p8 = Gate07B_Eval(10, 30.0, 35.0, 17.0, 3.527, 0.488, 0.1323, 5, 25.0, 3.0, 0.40, 0.08, fw);
   s23 = s23 && p8;
   ST_Report("S23 07B 判定（四项全过，不是 4 选 3）", s23, Util_B(p1) + Util_B(p2) + Util_B(p3) + Util_B(p4) + Util_B(p5) + Util_B(p6) + Util_B(p7) + Util_B(p8), passed, total);
   //--- S24：kb=95 → Li=89, Ei=93, nb=4, ER=1.0 → NB 失败
   SPivot lp, hp;
   ZeroMemory(lp);
   ZeroMemory(hp);
   int np = Scan_PivotsNBar(I, 95, 12, lp, hp);
   int li = 95 - lp.shift + 1;
   int ei = 95 - hp.shift + 1;
   ST_Cfg(cfg, 15.0, 1.5);
   bool p9 = Gate07BCore(I, li, ei, 95, cfg, g);
   bool s24 = (np == 2) && (li == 89) && (ei == 93) && ST_Rel(Ind_ERLeg(I, li, ei), 1.0) && !p9 && (g.failWhy == "NB");
   ST_Report("S24 腿太短 NB 失败", s24, "Li=" + Util_I(li) + " Ei=" + Util_I(ei) + " fail=" + g.failWhy, passed, total);
   //--- S29 回调撤单
   bool s29 = !Gate_RecheckCancelPure(0, 18.0, 25.0, 10.0, -1.0, 25.0, false) && !Gate_RecheckCancelPure(0, 30.0, 20.0, 30.0, 0.1, 25.0, false);
   s29 = s29 && Gate_RecheckCancelPure(1, 18.0, 25.0, 30.0, 0.1, 25.0, false) && !Gate_RecheckCancelPure(1, 30.0, 20.0, 10.0, -1.0, 25.0, false);
   s29 = s29 && Gate_RecheckCancelPure(2, 30.0, 20.0, 19.9, 0.05, 25.0, false) && Gate_RecheckCancelPure(2, 30.0, 20.0, 22.0, -0.01, 25.0, false) &&
         !Gate_RecheckCancelPure(2, 30.0, 20.0, 22.0, 0.05, 25.0, false);
   s29 = s29 && !Gate_RecheckCancelPure(1, 18.0, 25.0, 30.0, 0.1, 25.0, true) && !Gate_RecheckCancelPure(2, 30.0, 20.0, 19.9, -0.01, 25.0, true);
   ST_Report("S29 回调撤单", s29, "Gate_RecheckCancelPure", passed, total);
   //--- S31 ③ 模式隔离：07 不看 ADX（Inp07ADXMin=0），07B 不看大波段
   string f1 = "", f2 = "", f3 = "", f4 = "";
   bool a07 = Gate07_Eval(65.0, 10.0, 10, 0.45, 5, 6.0, 0.40, 0.15, 0.0, 18.0, 30.0, 20.0, f1);          // A/ATR=6.5, ADX=18
   bool a07b = Gate07B_Eval(10, 18.0, 30.0, 20.0, 6.5, 0.45, 0.10, 5, 25.0, 3.0, 0.40, 0.08, f2);
   bool b07 = Gate07_Eval(32.0, 10.0, 10, 0.45, 5, 6.0, 0.40, 0.15, 0.0, 28.0, 30.0, 20.0, f3);          // A/ATR=3.2
   bool b07b = Gate07B_Eval(10, 28.0, 30.0, 20.0, 3.2, 0.45, 0.10, 5, 25.0, 3.0, 0.40, 0.08, f4);
   bool iso = a07 && !a07b && (f2 == "ADX") && !b07 && (f3 == "RANGE") && b07b;
   SScanCfg live;
   Scan_CfgFromInputs(live);
   if(live.stratMode == (int)STRAT_07B) iso = iso && (live.r07MinRange == 0.0) && (live.r07MinER == 0.0) && (live.r07MinSlope == 0.0) && (live.r07ADXMin == 0.0);
   else iso = iso && (live.adxMin == 0.0) && (live.multMin == 0.0) && (live.erMin == 0.0) && (live.slopeMin == 0.0) && (live.pMa == 0) && (live.sb == 0);
   ST_Report("S31c 模式隔离", iso, Util_B(a07) + Util_B(a07b) + Util_B(b07) + Util_B(b07b) + " " + f2 + " " + f3, passed, total);
}

//--- S27, S30, S31①②：成本守卫、自动参数、账户规则
void ST_CostRules(int &passed, int &total)
{
   double est = 0.0, dC = 0.0, dP = 0.0, dS = 0.0;
   string which = "";
   double E1 = 0.0, S = 0.0, D = 0.0, dp = 0.0;
   //--- ①
   double dm1 = Cost_DMinPure(12.0, 0.30, 0.50, 0.0, 0.10, 0.0, 2000.0, 0.20, est, dC, dP, dS, which);
   bool s1 = ST_Near(dm1, 12.0, 1e-9) && ST_Near(est, 0.80, 1e-9) && ST_Near(dC, 8.0, 1e-9);
   Wave_GeomPure(1, 3600.0 - 148.75, 3600.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, 20.0, 0.0, E1, S, D, dp);
   s1 = s1 && !Cost_PassPure(D, dm1);                              // D=11.9 拒绝
   Wave_GeomPure(1, 3450.0, 3600.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, 20.0, 0.0, E1, S, D, dp);
   s1 = s1 && Cost_PassPure(D, dm1);                               // D=12.0（含 1e-9 容差）放行
   //--- ②
   double dm2 = Cost_DMinPure(5.0, 0.30, 0.50, 0.0, 0.10, 0.0, 2000.0, 0.20, est, dC, dP, dS, which);
   bool s2 = ST_Near(dm2, 8.0, 1e-9);
   Wave_GeomPure(1, 3500.0, 3600.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, 20.0, 0.0, E1, S, D, dp);
   s2 = s2 && Cost_PassPure(D, dm2);
   Wave_GeomPure(1, 3501.0, 3600.0, 37.0, 45.0, (int)SL_FIXED_PCT, 1.5, 78.6, 20.0, 0.0, E1, S, D, dp);
   s2 = s2 && !Cost_PassPure(D, dm2);
   //--- ③ ④ ⑤
   double dm3 = Cost_DMinPure(5.0, 0.30, 0.50, 0.0, 0.25, 0.5, 4400.0, 0.20, est, dC, dP, dS, which);
   double dm4 = Cost_DMinPure(5.0, 0.30, 0.50, 0.0, 0.25, 0.25, 2000.0, 0.20, est, dC, dP, dS, which);
   double dm5 = Cost_DMinPure(12.0, 0.30, 0.50, 0.0, 0.10, 0.0, 2000.0, 8.0, est, dC, dP, dS, which);
   bool s3 = ST_Near(dm3, 22.0, 1e-9) && ST_Near(dm4, 5.0, 1e-9) && ST_Near(dm5, 16.0, 1e-9);
   ST_Report("S27 成本守卫 D_min", s1 && s2 && s3, Util_D(dm1, 2) + " / " + Util_D(dm2, 2) + " / " + Util_D(dm3, 2) + " / " + Util_D(dm4, 2) + " / " + Util_D(dm5, 2), passed, total);
   //--- S30 自动参数
   int m7b = (int)STRAT_07B, m7 = (int)STRAT_07;
   bool a = (Scan_EffNPure(m7b, PERIOD_M15, 0) == 16) && (Scan_EffNPure(m7b, PERIOD_H1, 0) == 12) && (Scan_EffNPure(m7b, PERIOD_H4, 0) == 12);
   a = a && (Scan_EffLookbackPure(m7b, PERIOD_M15, 0, 16) == 2000) && (Scan_EffLookbackPure(m7b, PERIOD_H1, 0, 12) == 1000) && (Scan_EffLookbackPure(m7b, PERIOD_H4, 0, 12) == 600);
   a = a && Val_Lookback07B(2000, 16) && Val_Lookback07B(1000, 12) && Val_Lookback07B(600, 12);
   a = a && (Scan_EffMaxWaitPure(m7b, PERIOD_M15, 0, 16) == 16) && (Scan_EffMaxWaitPure(m7b, PERIOD_H1, 0, 12) == 12) && (Scan_EffMaxWaitPure(m7b, PERIOD_H4, 0, 12) == 12);
   bool b = (Scan_EffNPure(m7, PERIOD_M15, 0) == 96) && (Scan_EffNPure(m7, PERIOD_H1, 0) == 48) && (Scan_EffNPure(m7, PERIOD_H4, 0) == 30);
   b = b && (Scan_EffLookbackPure(m7, PERIOD_M15, 0, 96) == 2000) && (Scan_EffLookbackPure(m7, PERIOD_H1, 0, 48) == 1000) && (Scan_EffLookbackPure(m7, PERIOD_H4, 0, 30) == 500);
   b = b && (Scan_EffMaxWaitPure(m7, PERIOD_M15, 0, 96) == 96) && (Scan_EffMaxWaitPure(m7, PERIOD_H1, 0, 48) == 24) && (Scan_EffMaxWaitPure(m7, PERIOD_H4, 0, 30) == 12);
   bool cman = (Scan_EffNPure(m7b, PERIOD_H1, 20) == 20) && (Scan_EffNPure(m7, PERIOD_H1, 20) == 20);
   ST_Report("S30 自动参数", a && b && cman, Util_B(a) + Util_B(b) + Util_B(cman), passed, total);
   //--- S31 ① 账户规则
   string why = "";
   int LPE = (int)LPE_1000, FX = (int)SL_FIXED_PCT;
   bool r = (Val_AccountRules(true, false, true, false, true, true, false, LPE, 12.0, 0.10, FX, 45.0, why) == 0);            // 基准：全部合规才放行
   r = r && (Val_AccountRules(true, false, false, false, true, true, false, LPE, 12.0, 0.10, FX, 45.0, why) == -1);          // 默认拒绝真实账户
   r = r && (Val_AccountRules(true, false, true, true, true, true, false, LPE, 12.0, 0.10, FX, 45.0, why) == -1);            // 变体 A
   r = r && (Val_AccountRules(true, false, true, false, false, true, false, LPE, 12.0, 0.10, FX, 45.0, why) == -1);          // 新闻关
   r = r && (Val_AccountRules(true, false, true, false, true, false, false, LPE, 12.0, 0.10, FX, 45.0, why) == -1);          // 周末不平
   r = r && (Val_AccountRules(true, false, true, false, true, true, true, LPE, 12.0, 0.10, FX, 45.0, why) == -1);            // 测试器开关
   r = r && (Val_AccountRules(true, false, true, false, true, true, false, (int)LPE_400, 12.0, 0.10, FX, 45.0, why) == -1);  // 档位
   r = r && (Val_AccountRules(true, false, true, false, true, true, false, LPE, 11.0, 0.10, FX, 45.0, why) == -1);           // MinD<12
   r = r && (Val_AccountRules(true, false, true, false, true, true, false, LPE, 12.0, 0.15, FX, 45.0, why) == -1);           // CostToD>0.12
   r = r && (Val_AccountRules(true, false, true, false, true, true, false, LPE, 12.0, 0.10, (int)SL_ATR, 45.0, why) == -1);  // SL_ATR
   r = r && (Val_AccountRules(true, false, true, false, true, true, false, LPE, 12.0, 0.10, FX, 60.0, why) == -1);           // Stop≠45
   bool d = (Val_AccountRules(false, false, false, false, true, true, false, LPE, 5.0, 0.10, FX, 45.0, why) == 1);           // 模拟 MinD=5：通过并 WARN
   d = d && (Val_AccountRules(false, false, false, true, true, true, false, LPE, 12.0, 0.10, FX, 45.0, why) == 0);           // 模拟可开变体 A
   d = d && (Val_AccountRules(false, false, false, false, true, true, true, LPE, 12.0, 0.10, FX, 45.0, why) == -1);
   d = d && (Val_AccountRules(false, false, false, false, false, true, false, LPE, 12.0, 0.10, FX, 45.0, why) == -1);
   d = d && (Val_AccountRules(false, false, false, false, true, false, false, LPE, 12.0, 0.10, FX, 45.0, why) == -1);
   d = d && (Val_AccountRules(false, true, false, false, false, false, true, LPE, 12.0, 0.10, FX, 45.0, why) == 0);          // 测试器内可对照
   ST_Report("S31a 账户规则", r && d, Util_B(r) + Util_B(d), passed, total);
   //--- S31 ② 07B 回看根数
   ST_Report("S31b 07B 回看根数", Val_Lookback07B(400, 12) && !Val_Lookback07B(400, 40) && Val_Lookback07B(460, 40) && !Val_Lookback07B(347, 12),
             "Val_Lookback07B", passed, total);
}

// 把两套坐标的指标数组打包（S15 比较用）
void ST_Snap(double &dst[])
{
   int n = g_ind[0].n;
   ArrayResize(dst, n * 12);
   for(int k = 0; k < n; k++)
   {
      for(int s = 0; s < 2; s++)
      {
         int o = (k * 2 + s) * 6;
         dst[o] = g_ind[s].atr[k];
         dst[o + 1] = g_ind[s].pdi[k];
         dst[o + 2] = g_ind[s].mdi[k];
         dst[o + 3] = g_ind[s].adx[k];
         dst[o + 4] = g_ind[s].ema[k];
         dst[o + 5] = g_ind[s].slope[k];
      }
   }
}

void ST_ClearUsed()
{
   ArrayResize(g_usedEi, 0);
   ArrayResize(g_usedEiDir, 0);
   ArrayResize(g_usedLi, 0);
   ArrayResize(g_usedLiDir, 0);
   ArrayResize(g_usedLiCnt, 0);
}

// 逐根喂入方式（对应 OnTick 新 K 线路径：先喂指标，再用同一个评估函数；虚拟生命周期在这里独立再写一遍，
// 用来和 Replay_Run 互相校验）。返回布防序号
void ST_StepwiseArms(const MqlRates &rates[], const int n, const int maxWait, int &arms[])
{
   ArrayResize(arms, 0);
   int st = 0, armIdx = -1;
   SWave w;
   ZeroMemory(w);
   for(int i = 0; i < n; i++)
   {
      Ind_Feed(g_ind[0], rates[i].time, rates[i].high, rates[i].low, rates[i].close);
      Ind_Feed(g_ind[1], rates[i].time, rates[i].high, rates[i].low, rates[i].close);
      if(i < g_cfg.warmup) continue;
      double hi = rates[i].high, lo = rates[i].low;
      if(st == 1)
      {
         bool touched = (w.dir > 0) ? (lo <= w.E1) : (hi >= w.E1);
         if(touched) st = 2;
         else if(((w.dir > 0) ? (hi > w.H + TP37_EPS) : (lo < w.L - TP37_EPS)) || (i - armIdx >= maxWait)) st = 0;
      }
      if(st == 2)
      {
         bool stopped = (w.dir > 0) ? (lo <= w.S) : (hi >= w.S);
         bool tpHit = (w.dir > 0) ? (hi >= w.H) : (lo <= w.L);
         if(stopped) { Wave_MarkLowExhausted(w.startTime, w.dir); st = 0; continue; }
         if(tpHit)   { Wave_MarkLowExhaustedEx(w.startTime, w.dir, false); st = 0; continue; }
      }
      if(st != 0) continue;
      SWave cand;
      ZeroMemory(cand);
      string why = "";
      if(Scan_EvaluateCore(g_ind[0], g_ind[1], g_cfg, (int)DIR_BOTH, cand, why) != 1) continue;
      Wave_MarkHighUsed(cand.endTime, cand.dir);
      w = cand;
      st = 1;
      armIdx = i;
      int na = ArraySize(arms);
      ArrayResize(arms, na + 1, 16);
      arms[na] = i;
   }
}

//--- S15：短序列重放 vs 逐根喂入 —— 指标数组与布防序列完全相同（一致性自测 ①④）
// 在 OnInit 的状态恢复之前执行：此时 g_ind 与已用集合都是空的，结束后清空并恢复 g_cfg
void ST_Replay(int &passed, int &total)
{
   SScanCfg saveCfg = g_cfg;
   bool saveReplay = g_inReplay;
   MqlRates rates[];
   ArrayResize(rates, 100);
   for(int k = 0; k < 100; k++)
   {
      double c = 0.0, h = 0.0, l = 0.0;
      ST_Bar(k, c, h, l);
      ZeroMemory(rates[k]);
      rates[k].time = ST_Time(k);
      rates[k].open = c;                         // Ind_Feed（文档签名）以收盘价代替开盘价；这里保持一致
      rates[k].high = h;
      rates[k].low = l;
      rates[k].close = c;
   }
   int exp20[5] = {66, 73, 80, 87, 94};          // ADX 门槛 20：由独立 Python 参考实现算出
   int exp25[2] = {66, 73};                      // 默认门槛 25
   bool allOK = true;
   string detail = "";
   for(int pass = 0; pass < 2; pass++)
   {
      SScanCfg cfg;
      ST_Cfg(cfg, (pass == 0) ? 20.0 : 25.0, 3.0);
      g_cfg = cfg;
      //--- 方式一：重放（OnInit 路径用的 Replay_Run）
      Ind_Reset(g_ind[0], false);
      Ind_Reset(g_ind[1], true);
      ST_ClearUsed();
      SVirt v;
      ZeroMemory(v);
      int armsA[];
      Replay_Run(rates, 100, true, true, 3600, cfg.N, v, armsA);
      double snapA[];
      ST_Snap(snapA);
      double lastE1 = v.w.E1, lastS = v.w.S;
      //--- 方式二：逐根喂入
      Ind_Reset(g_ind[0], false);
      Ind_Reset(g_ind[1], true);
      ST_ClearUsed();
      int armsB[];
      g_inReplay = true;
      ST_StepwiseArms(rates, 100, cfg.N, armsB);
      g_inReplay = saveReplay;
      double snapB[];
      ST_Snap(snapB);
      //--- 比较
      int nExp = (pass == 0) ? 5 : 2;
      bool okArms = (ArraySize(armsA) == nExp) && (ArraySize(armsB) == nExp);
      for(int i = 0; okArms && i < nExp; i++)
      {
         int e = (pass == 0) ? exp20[i] : exp25[i];
         if(armsA[i] != e || armsB[i] != e) okArms = false;
      }
      bool okInd = (ArraySize(snapA) == ArraySize(snapB)) && (ArraySize(snapA) == 1200);
      for(int j = 0; okInd && j < ArraySize(snapA); j++)
      {
         if(snapA[j] != snapB[j]) okInd = false;
      }
      bool okGeo = true;
      // 最后一次布防（kb=94）的 E1 / S：实盘几何按最小报价单位取整，所以容差取一个 tick
      double geoTol = g_tickSize + 1e-6;
      if(pass == 0) okGeo = ST_Near(lastE1, 2074.3046323023686, geoTol) && ST_Near(lastS, 2072.4979095334434, geoTol) && (v.state == 0);
      if(!(okArms && okInd && okGeo))
      {
         allOK = false;
         detail += "pass" + Util_I(pass) + ": 重放布防 " + Util_I(ArraySize(armsA)) + " 次, 逐根 " + Util_I(ArraySize(armsB)) + " 次, 序列=" + Util_B(okArms) +
                   " 指标=" + Util_B(okInd) + " 几何=" + Util_B(okGeo) + " E1=" + DoubleToString(lastE1, 6) + " S=" + DoubleToString(lastS, 6) + "; ";
      }
   }
   ST_Report("S15 重放 = 逐根喂入（指标数组与布防序列）", allOK, detail, passed, total);
   //--- 收尾：清空自测留下的指标与已用集合，恢复阈值快照
   Ind_Reset(g_ind[0], false);
   Ind_Reset(g_ind[1], true);
   ST_ClearUsed();
   g_cfg = saveCfg;
   g_inReplay = saveReplay;
}

// 全部自测。任何一条失败 → 返回 false（OnInit 返回 INIT_FAILED）
bool SelfTest_All()
{
   int passed = 0, total = 0;
   ST_Geometry(passed, total);
   ST_Sizing(passed, total);
   ST_TzNews(passed, total);
   ST_Indicators(passed, total);
   ST_Gates(passed, total);
   ST_CostRules(passed, total);
   ST_Replay(passed, total);
   bool ok = (passed == total);
   if(ok) Log_Write(LOG_INFO, "SELFTEST", "SELFTEST PASS (" + Util_I(passed) + "/" + Util_I(total) + ")");
   else   Log_Write(LOG_ERROR, "SELFTEST", "SELFTEST FAIL (" + Util_I(passed) + "/" + Util_I(total) + ")");
   return ok;
}

//+------------------------------------------------------------------+
//| 状态处理（第 7 节转移表 / 9.2）                                  |
//+------------------------------------------------------------------+
// ST_ARMED 的新 K 线检查（挂单变更只在新 K 线）。返回 false 表示波段已被结束
bool Armed_NewBarChecks()
{
   int kb = g_ind[0].n - 1;
   if(kb < 0 || !g_wave.valid) return true;
   int dir = g_wave.dir;
   double hi = g_ind[0].h[kb], lo = g_ind[0].l[kb], cl = g_ind[0].c[kb];   // 多头坐标 = 原始价格
   //--- 1) bar1 创出新的极值：波段几何已冻结，不更新锚点，直接撤销（END_NEW_EXTREME）
   bool newExt = (dir > 0) ? (hi > g_wave.H + TP37_EPS) : (lo < g_wave.L - TP37_EPS);
   if(newExt)
   {
      Exit_CloseAll(END_NEW_EXTREME, "bar1 创出新极值 " + Util_P((dir > 0) ? hi : lo));
      return false;
   }
   //--- 2) 回调撤单（InpGateRecheck≥1，仅 07B，尚无任何成交）
   if(g_wave.filledCount == 0 && g_cfg.stratMode == (int)STRAT_07B && g_cfg.recheck >= 1)
   {
      int idx = (dir > 0) ? 0 : 1;
      int k2 = g_ind[idx].n - 1;
      if(Gate_RecheckCancel(g_ind[idx], k2))
      {
         Log_Write(LOG_INFO, "GATE_RECHECK", "回调中趋势条件转弱，撤单: mode=" + Util_I(g_cfg.recheck) + " bar1 +DI=" + Util_V(g_ind[idx].pdi[k2], 2) +
                   " -DI=" + Util_V(g_ind[idx].mdi[k2], 2) + " ADX=" + Util_V(g_ind[idx].adx[k2], 2) + " slope=" + Util_V(g_ind[idx].slope[k2], 4) +
                   " ADXMin=" + Util_D(g_cfg.adxMin, 1));
         Exit_CloseAll(END_GATE_RECHECK, "gate recheck");
         return false;
      }
   }
   //--- 3) 跌破起点 / 收盘或现价已到止损位：不入场（即使途经 37% 也不追）
   bool broke = (dir > 0) ? (lo < g_wave.L - TP37_EPS || cl <= g_wave.S) : (hi > g_wave.H + TP37_EPS || cl >= g_wave.S);
   bool gapped = (dir > 0) ? (g_tick.bid <= g_wave.S) : (g_tick.ask >= g_wave.S);
   if(g_wave.filledCount == 0 && (broke || gapped))
   {
      Exit_CloseAll(END_GAP_PAST_STOP, "price past stop before entry");
      return false;
   }
   //--- 4) 等待超时
   int waited = iBarShift(_Symbol, InpTimeframe, g_wave.armedTime, false);
   if(g_wave.filledCount == 0 && waited >= Scan_EffMaxWait())
   {
      Exit_CloseAll(END_EXPIRED, "waited " + Util_I(waited) + " bars");
      return false;
   }
   return true;
}

// ST_ARMED：每个 tick 先确认成交；新 K 线做撤销检查；再处理过滤窗口/永久跳过/重挂
void State_Armed(const bool newBar)
{
   if(g_cfg.entryMode == (int)ENTRY_LIMIT) Fill_Process();          // 可能直接进入 ST_IN_POSITION
   if(!g_wave.valid || g_state != ST_ARMED || g_closing) return;
   //--- 熔断暂停或手动暂停：尚无成交的波段直接撤销（不留待成交的挂单）
   if(g_ddPaused || InpManualPause || g_haltedToday || g_haltedWeek)
   {
      Exit_CloseAll(END_HALT, InpManualPause ? "manual pause" : "halted");
      return;
   }
   if(newBar)
   {
      if(!Armed_NewBarChecks()) return;
   }
   else if(!Lv_HasPending())
   {
      // 没有挂着的单（窗口内撤下，或市价对照模式）：现价已到止损位即作废
      bool gapped = (g_wave.dir > 0) ? (g_tick.bid <= g_wave.S) : (g_tick.ask >= g_wave.S);
      if(gapped)
      {
         Exit_CloseAll(END_GAP_PAST_STOP, "price past stop before entry");
         return;
      }
   }
   if(!Pend_Manage(newBar)) return;
   if(g_cfg.entryMode == (int)ENTRY_MARKET) Mkt_Try();
}

// ST_IN_POSITION：出场优先于加仓
void State_InPosition(const bool newBar)
{
   Exit_Manage();                               // 先出场、先确保 SL
   if(!g_wave.valid || g_state != ST_IN_POSITION || g_closing) return;
   Add_Manage(newBar);                          // 限价：处理新成交与跳过；市价对照：触及加仓
   if(!g_wave.valid || g_state != ST_IN_POSITION || g_closing) return;
   if(newBar && InpMaxHoldBars > 0 && g_firstFillTime > 0)
   {
      int held = iBarShift(_Symbol, InpTimeframe, g_firstFillTime, false);
      if(held >= InpMaxHoldBars)
      {
         Log_Write(LOG_INFO, "TP", "持有 " + Util_I(held) + " 根 >= InpMaxHoldBars " + Util_I(InpMaxHoldBars) + "，整组平仓");
         Exit_CloseAll(END_TIMEOUT, "max hold bars");
      }
   }
}

// NEWS_BE：重大数据前把整组止损移到均价（只收紧；价格条件不满足则保持原 S）
void News_ApplyBE()
{
   if(!g_wave.valid || g_wave.safeMode || g_state != ST_IN_POSITION) return;
   double avg = 0.0, vol = 0.0, fl = 0.0;
   int cnt = 0;
   Group_Stats(avg, vol, fl, cnt);
   if(cnt <= 0 || avg <= 0.0) return;
   int dir = g_wave.dir;
   double be = Util_NormPrice(avg);
   double minDist = MathMax(Util_StopsDist(), Util_FreezeDist());
   bool tighter = (dir > 0) ? (be > g_groupSL + g_tickSize * 0.5) : (be < g_groupSL - g_tickSize * 0.5);
   bool valid = (dir > 0) ? (g_tick.bid - be > minDist) : (be - g_tick.ask > minDist);
   if(!tighter || !valid) return;
   g_groupSL = be;
   Log_Write(LOG_INFO, "NEWS", "重大数据前（NEWS_BE）：SL 移到均价 " + Util_P(be) + "，撤销未成交挂单");
   Arm_CancelPendings("NEWS_BE");
   for(int j = 1; j <= g_wave.nPlanned && j < TP37_MAX_LEVELS; j++)
   {
      if(g_lvState[j] == LV_NONE) Lv_Skip(j, "NEWS_BE 后不再加仓");
   }
   Store_SaveAll();
   Exit_EnsureStops();
}

//+------------------------------------------------------------------+
//| 参数校验（第 4.1 节）                                            |
//+------------------------------------------------------------------+
// 纯函数：单波段风险封顶只接受 [0.25, 1.0]，没有「关闭」（≤0 或 >1.0 一律拒绝）
bool Val_WaveRiskPct(const double pct)
{
   return (pct >= 0.25 - TP37_EPS && pct <= TP37_HARD_MAX_WAVE_RISK_PCT + TP37_EPS);
}

// 纯函数：账户类型规则。返回 -1=拒绝（why 给出原因）；0=通过；1=通过但守卫低于风控 G13（仅测试器/模拟，须 WARN）
int Val_AccountRules(const bool isReal, const bool isTester, const bool allowReal, const bool addOn, const bool useNews,
                     const bool closeWeekend, const bool testerDisableCap, const int lotPerEquity, const double minD,
                     const double costToD, const int slVariant, const double stopPct, string &why)
{
   why = "";
   if(isReal)
   {
      if(!allowReal)        { why = "真实账户默认拒绝运行（InpAllowRealAccount=false）；本 EA 只用于策略测试器和模拟账户"; return -1; }
      if(addOn)             { why = "真实账户禁止 InpAddOnEnabled（变体 A 仅限回测/模拟，未批准实盘）"; return -1; }
      if(!useNews)          { why = "真实账户禁止关闭新闻过滤（InpUseNewsFilter=false）"; return -1; }
      if(!closeWeekend)     { why = "真实账户禁止关闭周末前平仓（InpCloseBeforeWeekend=false）"; return -1; }
      if(testerDisableCap)  { why = "真实账户禁止 InpTesterDisableRiskCap"; return -1; }
      if(lotPerEquity < (int)LPE_1000) { why = "真实账户禁止 InpLotPerEquity < LPE_1000"; return -1; }
      if(minD < TP37_HARD_MIN_D_REAL_USD - TP37_EPS) { why = "真实账户禁止 InpMinD_USD < 12（风控 G13）"; return -1; }
      if(costToD > 0.12 + TP37_EPS) { why = "真实账户禁止 InpCostMaxCostToD > 0.12（风控 G13）"; return -1; }
      if(slVariant != (int)SL_FIXED_PCT) { why = "真实账户禁止 InpSlVariant != SL_FIXED_PCT"; return -1; }
      if(MathAbs(stopPct - 45.0) > 1e-9) { why = "真实账户禁止 InpStopRetracePct != 45"; return -1; }
      return 0;
   }
   if(!isTester)
   {
      // 模拟账户：以下开关只能在策略测试器里做对照
      if(testerDisableCap)  { why = "模拟账户禁止 InpTesterDisableRiskCap（只能在策略测试器里对照）"; return -1; }
      if(!useNews)          { why = "模拟账户禁止关闭新闻过滤（只能在策略测试器里对照）"; return -1; }
      if(!closeWeekend)     { why = "模拟账户禁止关闭周末前平仓（只能在策略测试器里对照）"; return -1; }
   }
   if(minD < TP37_HARD_MIN_D_REAL_USD - TP37_EPS || costToD > 0.12 + TP37_EPS) return 1;
   return 0;
}

bool Val_Fail(const string msg)
{
   Log_Write(LOG_ERROR, "INIT", "参数错误: " + msg);
   return false;
}

// 第 4.1 节全部参数范围检查（不含账户类型规则）。任何一条不满足 → false（OnInit 返回 INIT_PARAMETERS_INCORRECT）
bool Init_ValidateInputs()
{
   if(InpTimeframe != PERIOD_M15 && InpTimeframe != PERIOD_H1 && InpTimeframe != PERIOD_H4)
      return Val_Fail("InpTimeframe 只能是 M15 / H1 / H4");
   if(InpMagic <= 0) return Val_Fail("InpMagic 必须 > 0");
   if(InpBrokerGMTOffsetWinter < -12 || InpBrokerGMTOffsetWinter > 14) return Val_Fail("InpBrokerGMTOffsetWinter 须在 [-12, 14]");
   //--- 入场 / 止损价位
   if(!(InpEntryRetracePct > 0.0 && InpEntryRetracePct + 5.0 <= InpStopRetracePct + TP37_EPS && InpStopRetracePct <= TP37_HARD_MAX_SL_RET_PCT + TP37_EPS))
      return Val_Fail("须满足 0 < InpEntryRetracePct+5 <= InpStopRetracePct <= 78.6");
   if(!(InpEntryRetracePct <= InpLateEntryMaxPct + TP37_EPS && InpLateEntryMaxPct < InpStopRetracePct))
      return Val_Fail("须满足 InpEntryRetracePct <= InpLateEntryMaxPct < InpStopRetracePct");
   if(InpAddStepUSD < TP37_HARD_MIN_ADD_STEP_USD - TP37_EPS || InpAddStepUSD > 10.0 + TP37_EPS)
      return Val_Fail("InpAddStepUSD 须在 [2.00, 10.00]");
   if(InpPipSize <= 0.0) return Val_Fail("InpPipSize 必须 > 0");
   if(InpMaxAdds < 0 || InpMaxAdds > TP37_HARD_MAX_ADDS) return Val_Fail("InpMaxAdds 须在 [0, 3]");
   if(InpMaxOpenPositions < 1 || InpMaxOpenPositions > TP37_HARD_MAX_OPEN_POSITIONS) return Val_Fail("InpMaxOpenPositions 须在 [1, 4]");
   if(InpAddOnEnabled && InpMaxAdds + 1 > InpMaxOpenPositions) return Val_Fail("须满足 InpMaxAdds+1 <= InpMaxOpenPositions");
   if(InpMinAddToStopUSD < 0.0) return Val_Fail("InpMinAddToStopUSD 须 >= 0");
   if(InpStopBufferUSD < 0.0) return Val_Fail("InpStopBufferUSD 须 >= 0");
   //--- 风险预算
   if(!Val_WaveRiskPct(InpMaxWaveRiskPct)) return Val_Fail("InpMaxWaveRiskPct 须在 [0.25, 1.0]（封顶不可关闭）");
   if(InpRiskSlipUSD < TP37_HARD_MIN_SLIP_USD - TP37_EPS) return Val_Fail("InpRiskSlipUSD 须 >= 0.50");
   if(InpMaxSpreadUSD < 0.20 - TP37_EPS) return Val_Fail("InpMaxSpreadUSD 须 >= 0.20");
   if(InpRiskSpreadUSD < 0.0 || InpRiskGapBufATR < 0.0 || InpRiskCommUSD < 0.0 || InpStressGapATR < 0.0)
      return Val_Fail("InpRiskSpreadUSD / InpRiskGapBufATR / InpRiskCommUSD / InpStressGapATR 须 >= 0");
   if(InpStressMaxPct <= 0.0) return Val_Fail("InpStressMaxPct 须 > 0");
   if(InpFixedLot < 0.0 || InpMaxLot <= 0.0) return Val_Fail("InpFixedLot 须 >= 0 且 InpMaxLot 须 > 0");
   if(InpCapPriority != 0 && InpCapPriority != 1) return Val_Fail("InpCapPriority 只能是 0 或 1");
   if(InpMinMarginLevelPct < 0.0) return Val_Fail("InpMinMarginLevelPct 须 >= 0");
   //--- 成本守卫
   if(InpMinD_USD < 5.0 - TP37_EPS || InpMinD_USD > 25.0 + TP37_EPS) return Val_Fail("InpMinD_USD 须在 [5, 25]");
   if(InpCostMaxCostToD < 0.03 - TP37_EPS || InpCostMaxCostToD > 0.25 + TP37_EPS) return Val_Fail("InpCostMaxCostToD 须在 [0.03, 0.25]");
   if(InpCostMinStopPct < 0.0 || InpCostMinStopPct > 1.0 + TP37_EPS) return Val_Fail("InpCostMinStopPct 须在 [0, 1.0]");
   //--- 波段识别公共参数
   if(InpADXPeriod < 5 || InpADXPeriod > 50 || InpATRPeriod < 5 || InpATRPeriod > 50) return Val_Fail("InpADXPeriod / InpATRPeriod 须在 [5, 50]");
   if(InpMinBars < 3 || InpMinBars > 20) return Val_Fail("InpMinBars 须在 [3, 20]");
   if(InpSwingLookbackN < 0 || (InpSwingLookbackN > 0 && InpSwingLookbackN < 4) || InpSwingLookbackN > 500)
      return Val_Fail("InpSwingLookbackN 须为 0（自动）或 [4, 500]");
   if(InpLookbackBars < 0) return Val_Fail("InpLookbackBars 须 >= 0（0=自动）");
   if(InpMaxWaitBars < 0) return Val_Fail("InpMaxWaitBars 须 >= 0（0=自动）");
   if(InpFractalBars < 1 || InpFractalBars > 10) return Val_Fail("InpFractalBars 须在 [1, 10]");
   if(InpZigZagATRMult <= 0.0) return Val_Fail("InpZigZagATRMult 须 > 0");
   if(InpPbStartATR < 0.0) return Val_Fail("InpPbStartATR 须 >= 0");
   if(InpMaxPerL < 1) return Val_Fail("InpMaxPerL 须 >= 1");
   if(InpGapMaxATR < 0.0) return Val_Fail("InpGapMaxATR 须 >= 0");
   //--- 趋势判定阈值：只检查当前模式实际使用的那一组（另一组被忽略，INIT 日志注明「未使用」）
   if(InpStratMode == STRAT_07B)
   {
      if(InpGateADXMin < 15.0 - TP37_EPS || InpGateADXMin > 40.0 + TP37_EPS) return Val_Fail("InpGateADXMin 须在 [15, 40]");
      if(InpGateMinMult < 1.5 - TP37_EPS || InpGateMinMult > 6.0 + TP37_EPS) return Val_Fail("InpGateMinMult 须在 [1.5, 6.0]");
      if(InpGateERMin < 0.20 - TP37_EPS || InpGateERMin > 0.60 + TP37_EPS) return Val_Fail("InpGateERMin 须在 [0.20, 0.60]");
      if(InpGateSlopeMin < 0.03 - TP37_EPS || InpGateSlopeMin > 0.20 + TP37_EPS) return Val_Fail("InpGateSlopeMin 须在 [0.03, 0.20]");
      if(InpMaPeriod < 20 || InpMaPeriod > 100) return Val_Fail("InpMaPeriod 须在 [20, 100]");
      if(InpMaSlopeBars < 5 || InpMaSlopeBars > 20) return Val_Fail("InpMaSlopeBars 须在 [5, 20]");
      if(InpGateAt != 0 && InpGateAt != 1) return Val_Fail("InpGateAt 只能是 0 或 1");
      if(InpGateRecheck < 0 || InpGateRecheck > 2) return Val_Fail("InpGateRecheck 只能是 0 / 1 / 2");
      if(InpGateERWin != 0 && InpGateERWin != 10) return Val_Fail("InpGateERWin 只能是 0 或 10");
      if(!Val_Lookback07B(Scan_EffLookback(), Scan_EffN()))
         return Val_Fail("07B 模式回看根数 " + Util_I(Scan_EffLookback()) + " 不足，须 >= 300 + 4×N = " + Util_I(TP37_WARMUP_BARS_07B + 4 * Scan_EffN()));
   }
   else if(InpStratMode != STRAT_07) return Val_Fail("InpStratMode 只能是 STRAT_07B 或 STRAT_07");
   //--- 止损变体
   if(InpSlVariant == SL_ATR)
   {
      if(InpSlDistATR < 1.0 - TP37_EPS || InpSlDistATR > 2.0 + TP37_EPS) return Val_Fail("InpSlDistATR 须在 [1.0, 2.0]");
      if(InpSlMaxRetPct < InpEntryRetracePct + 5.0 - TP37_EPS || InpSlMaxRetPct > TP37_HARD_MAX_SL_RET_PCT + TP37_EPS)
         return Val_Fail("InpSlMaxRetPct 须在 [InpEntryRetracePct+5, 78.6]");
   }
   else if(InpSlVariant != SL_FIXED_PCT) return Val_Fail("InpSlVariant 只能是 SL_FIXED_PCT 或 SL_ATR");
   //--- 熔断
   if(!(InpMaxDailyLossPct > 0.0 && InpMaxDailyLossPct <= TP37_HARD_MAX_DAILY_LOSS_PCT + TP37_EPS)) return Val_Fail("InpMaxDailyLossPct 须在 (0, 2.0]");
   if(!(InpMaxWeeklyLossPct > 0.0 && InpMaxWeeklyLossPct <= TP37_HARD_MAX_WEEKLY_LOSS_PCT + TP37_EPS)) return Val_Fail("InpMaxWeeklyLossPct 须在 (0, 4.0]");
   if(!(InpDrawdownPausePct > 0.0 && InpDrawdownPausePct < InpDrawdownKillPct && InpDrawdownKillPct <= TP37_HARD_MAX_DD_KILL_PCT + TP37_EPS))
      return Val_Fail("须满足 0 < InpDrawdownPausePct < InpDrawdownKillPct <= 8.0");
   if(InpMaxConsecLosses < 1 || InpMaxWavesPerDay < 1) return Val_Fail("InpMaxConsecLosses / InpMaxWavesPerDay 须 >= 1");
   if(InpMaxOrderRetries < 1 || InpMaxOrderRetries > 10) return Val_Fail("InpMaxOrderRetries 须在 [1, 10]");
   if(InpSlippageUSD < 0.0) return Val_Fail("InpSlippageUSD 须 >= 0");
   //--- 止盈
   if(InpTPMode == TP_FIXED_PIPS && InpTPFixedPips <= 0.0) return Val_Fail("InpTPFixedPips 须 > 0");
   if(InpTPMode == TP_R_MULTIPLE && InpTPRMultiple <= 0.0) return Val_Fail("InpTPRMultiple 须 > 0");
   if(InpTPMode == TP_FIB && InpTPFib <= 0.0) return Val_Fail("InpTPFib 须 > 0");
   if(InpTPMode == TP_TRAILING && (InpTrailStartR <= 0.0 || InpTrailATRMult <= 0.0)) return Val_Fail("InpTrailStartR / InpTrailATRMult 须 > 0");
   if(InpTPBufUSD < 0.0 || InpBeTriggerR < 0.0 || InpMaxHoldBars < 0) return Val_Fail("InpTPBufUSD / InpBeTriggerR / InpMaxHoldBars 须 >= 0");
   //--- 时段（HHMM）
   if(!Util_ValidHHMM(InpFridayNoEntryNY) || !Util_ValidHHMM(InpFridayFlatNY) || !Util_ValidHHMM(InpRolloverStartNY) || !Util_ValidHHMM(InpRolloverEndNY))
      return Val_Fail("HHMM 类参数（周五/换日）的小时须 0–23、分钟须 0–59");
   if(InpWeekOpenBlockMin < 0 || InpWeekOpenBlockMin > 1440) return Val_Fail("InpWeekOpenBlockMin 须在 [0, 1440]");
   //--- 新闻
   if(InpNewsNFPBeforeMin < 0 || InpNewsNFPAfterMin < 0 || InpNewsCPIBeforeMin < 0 || InpNewsCPIAfterMin < 0 || InpNewsFOMCBeforeMin < 0 ||
      InpNewsFOMCAfterMin < 0 || InpNewsOtherBeforeMin < 0 || InpNewsOtherAfterMin < 0 || InpNewsFlattenLeadMin < 0)
      return Val_Fail("新闻窗口分钟数须 >= 0");
   if(InpNewsNFPBeforeMin > 180 || InpNewsNFPAfterMin > 180 || InpNewsCPIBeforeMin > 180 || InpNewsCPIAfterMin > 180 || InpNewsFOMCBeforeMin > 180 ||
      InpNewsFOMCAfterMin > 180 || InpNewsOtherBeforeMin > 180 || InpNewsOtherAfterMin > 180 || InpNewsFlattenLeadMin > 180)
      return Val_Fail("新闻窗口分钟数须 <= 180");
   datetime mf[], mt[];
   if(!News_ParseManual(InpNewsManualWindows, mf, mt))
      return Val_Fail("InpNewsManualWindows 无法解析（格式: 2026.12.11 15:25-15:45;2026.12.17 21:55-22:30，UTC）");
   int bd[];
   if(!Guard_ParseBlockDates(InpBlockDates, bd)) return Val_Fail("InpBlockDates 无法解析（格式: 12.24,12.25）");
   return true;
}

//+------------------------------------------------------------------+
//| 初始化辅助                                                       |
//+------------------------------------------------------------------+
void Init_ResetGlobals()
{
   g_state = ST_SCAN;
   ZeroMemory(g_wave);
   ZeroMemory(g_replayWave);
   ArrayResize(g_usedEi, 0);
   ArrayResize(g_usedLi, 0);
   ArrayResize(g_usedEiDir, 0);
   ArrayResize(g_usedLiDir, 0);
   ArrayResize(g_usedLiCnt, 0);
   g_lastBarTime = 0;
   g_dayKey = 0;
   g_weekKey = 0;
   g_dayStartEquity = 0.0;
   g_weekStartEquity = 0.0;
   g_peakEquity = 0.0;
   g_haltedToday = false;
   g_haltedWeek = false;
   g_ddPaused = false;
   g_killed = false;
   g_consecLosses = 0;
   g_wavesToday = 0;
   g_closing = false;
   g_pointPerUsd = 1.0;
   g_contractDigits = 2;
   g_lockHeartbeat = 0;
   ZeroMemory(g_cfg);
   g_initOK = false;
   g_isTester = false;
   g_isOptim = false;
   g_isReal = false;
   g_useGV = false;
   g_indReady = false;
   g_inReplay = false;
   g_firstTickDone = false;
   ZeroMemory(g_tick);
   g_tickValid = false;
   g_tickSize = 0.0;
   g_volStep = 0.0;
   g_volMin = 0.0;
   g_volMax = 0.0;
   g_contract = 0.0;
   g_logFileName = "";
   g_logHandle = INVALID_HANDLE;
   g_fileLogEnabled = false;
   ArrayResize(g_thrKeys, 0);
   ArrayResize(g_thrTimes, 0);
   ArrayResize(g_onceKeys, 0);
   g_oncePos = 0;
   g_drawEnabled = false;
   g_panelEnabled = false;
   g_lastPanelTime = 0;
   g_nextWaveId = 1;
   Lv_Reset();
   g_pendPulled = false;
   g_groupSL = 0.0;
   g_groupTP = 0.0;
   g_recheckDone = false;
   g_firstFillTime = 0;
   g_trailExtreme = 0.0;
   g_closeReason = END_NONE;
   g_lastEndReason = END_NONE;
   g_closeMsg = "";
   ArrayResize(g_newsTime, 0);
   ArrayResize(g_newsType, 0);
   ArrayResize(g_manFrom, 0);
   ArrayResize(g_manTo, 0);
   g_newsLoaded = false;
   g_newsLastEvent = 0;
   ArrayResize(g_blockDates, 0);
   g_tzState = -1;
   g_lockHeld = false;
   g_lockLost = false;
   g_lockBeatMs = 0;
   g_peakSaved = 0.0;
   g_keyCheckTime = 0;
   g_winCheckTime = 0;
   g_winBlocked = false;
   g_winWhy = "";
   g_guardBelowG13 = false;
   g_lastDMin = 0.0;
   g_lastDMinDetail = "";
   g_lastLotsEq = 0.0;
   g_lastLotsCap = 0.0;
   g_lastLotsStress = 0.0;
   g_replayPending = false;
   g_replayBarTime = 0;
   g_minSlot = 0;
   g_minFriFlat = false;
   g_minNewsLead = false;
}

// OnInit 中途失败时的统一收尾：释放实例锁、关闭日志文件
int Init_Abort(const int code, const string msg)
{
   if(msg != "") Log_Write(LOG_ERROR, "INIT", msg);
   Lock_Release();
   if(g_logHandle != INVALID_HANDLE)
   {
      FileClose(g_logHandle);
      g_logHandle = INVALID_HANDLE;
   }
   return code;
}

// INIT 日志：模式、实际使用的全部阈值、未使用的另一组、守卫档位、pip 口径、变体状态
void Init_LogSummary()
{
   string acc = g_isTester ? "策略测试器" : (g_isReal ? "真实账户" : "模拟账户");
   Log_Write(LOG_INFO, "INIT", "TrendPullback37 v1.2 品种=" + _Symbol + " 周期=" + EnumToString(InpTimeframe) + " 账户=" + acc + " 魔术号=" + Util_I(InpMagic) +
             " 合约大小=" + Util_D(g_contract, 2) + " 手数步长=" + Util_D(g_volStep, g_contractDigits) + " 最小手数=" + Util_D(g_volMin, g_contractDigits) +
             " tick=" + Util_D(g_tickSize, _Digits) + " 1美元=" + Util_D(g_pointPerUsd, 4) + " 价格单位");
   Log_Warn("INIT", "本 EA 只用于策略测试器和模拟账户：07b 回测结论为 FAIL（样本不足、成本与止损距离矛盾），07 同样未通过；没有统计证据表明策略有效");
   int effN = Scan_EffN();
   if(InpStratMode == STRAT_07B)
   {
      Log_Write(LOG_INFO, "INIT", "趋势判定模式=STRAT_07B（四项全部通过才算，不是 4 选 3）: ADX(" + Util_I(InpADXPeriod) + ",Wilder)>=" + Util_D(InpGateADXMin, 1) +
                " 且 +DI>-DI; A/ATR" + Util_I(InpATRPeriod) + "[Ei]>=" + Util_D(InpGateMinMult, 2) + "; ER>=" + Util_D(InpGateERMin, 2) + "; EMA" + Util_I(InpMaPeriod) +
                " 最近 " + Util_I(InpMaSlopeBars) + " 根斜率>=" + Util_D(InpGateSlopeMin, 3) + " ATR/根; 腿最少 " + Util_I(InpMinBars) + " 根; 判定时点 GateAt=" + Util_I(InpGateAt) +
                " Recheck=" + Util_I(InpGateRecheck) + " ERWin=" + Util_I(InpGateERWin) + "; N=" + Util_I(effN) + " 回看=" + Util_I(Scan_EffLookback()) +
                " 最长等待=" + Util_I(Scan_EffMaxWait()) + " 预热=" + Util_I(TP37_WARMUP_BARS_07B) + " 根");
      Log_Write(LOG_INFO, "INIT", "Inp07MinRangeATR / Inp07MinER / Inp07MinSlope / Inp07ADXMin 在 STRAT_07B 模式下未使用（不读取）");
   }
   else
   {
      Log_Write(LOG_INFO, "INIT", "趋势判定模式=STRAT_07（大波段规则，仅对照）: A>=" + Util_D(Inp07MinRangeATR, 2) + "×ATR; ER>=" + Util_D(Inp07MinER, 2) +
                "; 叶子斜率>=" + Util_D(Inp07MinSlope, 3) + "; ADX 下限=" + Util_D(Inp07ADXMin, 1) + "（0=不看 ADX）; 腿最少 " + Util_I(InpMinBars) + " 根; N=" + Util_I(effN) +
                " 回看=" + Util_I(Scan_EffLookback()) + " 最长等待=" + Util_I(Scan_EffMaxWait()));
      Log_Write(LOG_INFO, "INIT", "InpGateADXMin / InpGateMinMult / InpGateERMin / InpGateSlopeMin / InpMaPeriod / InpMaSlopeBars / InpGateAt / InpGateRecheck / InpGateERWin 在 STRAT_07 模式下未使用（不读取）");
   }
   Log_Write(LOG_INFO, "INIT", "入场=" + ((InpEntryMode == ENTRY_LIMIT) ? "ENTRY_LIMIT（布防即挂出全部限价单，锚点布防即冻结）" : "ENTRY_MARKET（仅研究/对照）") +
             " 入场回调=" + Util_D(InpEntryRetracePct, 1) + "% 止损=" + ((InpSlVariant == SL_FIXED_PCT) ? ("SL_FIXED_PCT " + Util_D(InpStopRetracePct, 1) + "%") :
             ("SL_ATR " + Util_D(InpSlDistATR, 2) + "×ATR, 最深 " + Util_D(InpSlMaxRetPct, 1) + "%")) + " 缓冲=" + Util_D(InpStopBufferUSD, 2) +
             " 止盈模式=" + EnumToString(InpTPMode) + " 方向=" + EnumToString(InpDirMode));
   Log_Write(LOG_INFO, "INIT", "守卫档位: InpMinD_USD=" + Util_D(InpMinD_USD, 2) + " InpCostMaxCostToD=" + Util_D(InpCostMaxCostToD, 2) + " InpCostMinStopPct=" +
             Util_D(InpCostMinStopPct, 2) + "; 风险封顶=" + Util_D(MathMin(InpMaxWaveRiskPct, TP37_HARD_MAX_WAVE_RISK_PCT), 2) + "%（硬上限 " +
             Util_D(TP37_HARD_MAX_WAVE_RISK_PCT, 1) + "%，不可关闭）手数模式=" + EnumToString(InpLotMode) + " 档位=" + Util_I((int)InpLotPerEquity) +
             " 日亏=" + Util_D(InpMaxDailyLossPct, 2) + "% 周亏=" + Util_D(InpMaxWeeklyLossPct, 2) + "% 回撤暂停/下线=" + Util_D(InpDrawdownPausePct, 1) + "/" +
             Util_D(InpDrawdownKillPct, 1) + "%");
   if(g_guardBelowG13) Log_Warn("INIT", "WARN: 违反风控 G13，仅限测试器/模拟（InpMinD_USD=" + Util_D(InpMinD_USD, 2) + " < 12 或 InpCostMaxCostToD=" + Util_D(InpCostMaxCostToD, 2) + " > 0.12）");
   if(InpAddOnEnabled) Log_Warn("ADDON_WARN", "变体 A 仅限回测/模拟，未批准实盘（InpAddOnEnabled=true，最多加仓 " + Util_I(InpMaxAdds) + " 次，步长 " + Util_D(InpAddStepUSD, 2) + " 美元，每张手数相同）");
   else Log_Write(LOG_INFO, "INIT", "变体 B（默认）：只在 " + Util_D(InpEntryRetracePct, 1) + "% 挂一张限价单，不加仓");
   Log_Warn("INIT", "pip 口径: InpPipSize=" + Util_D(InpPipSize, 2) + " 美元/pip（黄金 1 pip 口径各券商不同；TP_FIXED_PIPS " + Util_D(InpTPFixedPips, 0) + " pip = " +
            Util_D(InpTPFixedPips * InpPipSize, 2) + " 美元，请核对）");
   if(InpTesterDisableRiskCap) Log_Warn("INIT", "InpTesterDisableRiskCap=true：仅策略测试器内有效的对照开关，封顶被临时放开，结果不得用于实盘结论");
   if(!InpUseNewsFilter || InpNewsMode == NEWS_OFF) Log_Warn("INIT", "新闻过滤已关闭（仅策略测试器对照）");
   if(!InpCloseBeforeWeekend) Log_Warn("INIT", "周末前平仓已关闭（仅策略测试器对照）");
   if(InpNewsMode == NEWS_CSV_CALENDAR) Log_Warn("INIT", "NEWS_CSV_CALENDAR：本实现只读 Common 文件夹里的本地 CSV，不使用终端内置日历，行为与 NEWS_CSV 相同");
   Log_Write(LOG_INFO, "INIT", "时区: 冬令偏移 GMT+" + Util_I(InpBrokerGMTOffsetWinter) + " 夏令规则=" + EnumToString(InpBrokerDSTMode) + " 自检状态=" +
             ((g_tzState == 1) ? "通过" : ((g_tzState == 0) ? "失败" : "暂无法自检")));
}

//+------------------------------------------------------------------+
//| 事件：OnInit（第 9.1 节）                                        |
//+------------------------------------------------------------------+
int OnInit()
{
   Init_ResetGlobals();
   g_isTester = (MQLInfoInteger(MQL_TESTER) != 0);
   g_isOptim = (MQLInfoInteger(MQL_OPTIMIZATION) != 0);
   ENUM_ACCOUNT_TRADE_MODE tm = (ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE);
   // 策略测试器不产生真实交易，按测试器规则处理；测试器以外，只要不是 DEMO/CONTEST 一律按真实账户处理
   g_isReal = (!g_isTester && tm != ACCOUNT_TRADE_MODE_DEMO && tm != ACCOUNT_TRADE_MODE_CONTEST);
   g_useGV = InpStateUseGV && !g_isOptim;
   g_drawEnabled = InpDrawChart && !g_isOptim && (!g_isTester || MQLInfoInteger(MQL_VISUAL_MODE) != 0);
   g_panelEnabled = InpShowPanel && !g_isOptim && (!g_isTester || MQLInfoInteger(MQL_VISUAL_MODE) != 0);
   //--- 日志文件（Common\Files；优化模式不写）
   g_fileLogEnabled = InpLogToFile && !g_isOptim;
   if(g_fileLogEnabled)
   {
      g_logFileName = "TP37_" + _Symbol + "_" + IntegerToString(InpMagic) + (g_isTester ? "_tester" : "") + ".log";
      g_logHandle = FileOpen(g_logFileName, FILE_READ | FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ, '\t', CP_UTF8);
      if(g_logHandle != INVALID_HANDLE) FileSeek(g_logHandle, 0, SEEK_END);
      else Print("[TP37][ERROR][INIT] 日志文件打不开: " + g_logFileName + "，只输出到 Experts 日志");
   }
   //--- 1) 参数校验
   if(!Init_ValidateInputs()) return Init_Abort(INIT_PARAMETERS_INCORRECT, "");
   //--- 2) 环境与账户类型规则（真实账户默认拒绝；本 EA 不含任何自动打开真实账户的逻辑）
   string whyAcc = "";
   int ar = Val_AccountRules(g_isReal, g_isTester, InpAllowRealAccount, InpAddOnEnabled, InpUseNewsFilter, InpCloseBeforeWeekend,
                             InpTesterDisableRiskCap, (int)InpLotPerEquity, InpMinD_USD, InpCostMaxCostToD, (int)InpSlVariant,
                             InpStopRetracePct, whyAcc);
   if(ar < 0) return Init_Abort(INIT_PARAMETERS_INCORRECT, whyAcc);
   g_guardBelowG13 = (ar == 1);
   if(!g_isTester && InpNewsMode == NEWS_OFF) return Init_Abort(INIT_PARAMETERS_INCORRECT, "InpNewsMode=NEWS_OFF 只能在策略测试器里对照（等同于关闭新闻过滤）");
   if(g_isReal) Log_Warn("INIT", "当前是真实账户且 InpAllowRealAccount=true：07b/07 回测均未通过，本 EA 未获实盘批准，风险自负");
   ENUM_ACCOUNT_MARGIN_MODE mm = (ENUM_ACCOUNT_MARGIN_MODE)AccountInfoInteger(ACCOUNT_MARGIN_MODE);
   if(mm != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
   {
      if(!InpAllowNetting) return Init_Abort(INIT_PARAMETERS_INCORRECT, "账户不是 Hedging 模式且 InpAllowNetting=false，拒绝运行");
      Log_Warn("INIT", "账户为 Netting 模式（InpAllowNetting=true）：同品种只有一笔合并持仓，加仓按合并后的手数与均价管理");
   }
   if(StringFind(_Symbol, "XAU") < 0 && StringFind(_Symbol, "GOLD") < 0)
      Log_Warn("INIT", "品种 " + _Symbol + " 看起来不是黄金；美元口径的参数（点差、步长、D 下限）按「价格单位=美元」解释，请核对");
   //--- 3) 策略测试器：清掉上一次回测留下的全局变量
   if(g_isTester) GlobalVariablesDeleteAll(TP37_GV_PREFIX);
   //--- 4) 常量
   g_contract = Size_Contract();
   g_volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   g_volMin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   g_volMax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   g_tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   if(g_tickSize <= 0.0) g_tickSize = _Point;
   g_pointPerUsd = 1.0;                         // 假设（第 15 节）：报价货币为美元，1 美元 = 1 个价格单位
   g_contractDigits = Util_StepDigits(g_volStep);
   if(g_contract <= 0.0 || g_volStep <= 0.0 || g_volMin <= 0.0 || g_tickSize <= 0.0 || tickValue <= 0.0)
      return Init_Abort(INIT_FAILED, "合约大小 / 手数步长 / tick 价值异常: contract=" + Util_D(g_contract, 2) + " step=" + Util_D(g_volStep, 4) +
                        " min=" + Util_D(g_volMin, 4) + " tickValue=" + Util_D(tickValue, 5));
   double expectTV = g_contract * g_tickSize;
   if(MathAbs(tickValue - expectTV) > 0.05 * expectTV)
      Log_Warn("INIT", "tick 价值 " + Util_D(tickValue, 5) + " 与 合约大小×tick " + Util_D(expectTV, 5) + " 不一致（账户币种可能不是美元）：亏损预算按美元口径计算，请核对");
   //--- 5) 指标：不创建任何指标句柄，ATR / ADX / DI / EMA 全部在 EA 内自写
   Scan_CfgFromInputs(g_cfg);
   Ind_Reset(g_ind[0], false);
   Ind_Reset(g_ind[1], true);
   //--- 6) 时区自检（非测试器自检未通过时不布防，只管理已有持仓）
   Tz_InitSelfCheck();
   //--- 7) 单实例锁
   if(!Lock_Acquire()) return Init_Abort(INIT_FAILED, "");
   //--- 8) 自测
   if(InpRunSelfTest)
   {
      if(!SelfTest_All()) return Init_Abort(INIT_FAILED, "SELFTEST FAIL：自测未通过，拒绝运行");
   }
   //--- 9) 新闻日历（只读 Common 文件夹里的本地 CSV）。加载失败不拒绝启动，但失败安全下不开新仓
   News_ParseManual(InpNewsManualWindows, g_manFrom, g_manTo);
   Guard_ParseBlockDates(InpBlockDates, g_blockDates);
   if(News_FilterActive())
   {
      if(!News_Load())
      {
         if(InpNewsFailSafe) Log_Warn("NEWS", "新闻日历不可用：失败安全生效，不开新仓（请把 " + InpNewsFile + " 放到 Common\\Files）");
         else Log_Warn("NEWS", "新闻日历不可用且 InpNewsFailSafe=false：只按手动暂停窗过滤");
      }
   }
   //--- 10) 交易对象
   g_trade.SetExpertMagicNumber((ulong)InpMagic);
   g_trade.SetDeviationInPoints((ulong)MathMax(0.0, MathRound(InpSlippageUSD * g_pointPerUsd / _Point)));
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetAsyncMode(false);
   g_trade.LogLevel(LOG_LEVEL_ERRORS);
   //--- 11) 状态恢复
   Util_RefreshTick();
   bool hadState = Store_LoadAll();
   Guard_ReconstructDayStart();                 // GV 没有本日/本周快照时按成交历史倒推，不用当前净值冒充日初
   if(g_killed && InpResetHaltSwitch)
   {
      g_killed = false;
      g_ddPaused = false;
      g_peakEquity = AccountInfoDouble(ACCOUNT_EQUITY);
      Store_SaveGuards();
      Log_Warn("HALT", "InpResetHaltSwitch=true：永久停机标志已清除，净值峰值重置为当前净值。请把 InpResetHaltSwitch 改回 false");
   }
   else if(InpResetHaltSwitch) Log_Warn("HALT", "InpResetHaltSwitch=true 但当前没有停机标志，请改回 false");
   Store_Recover(hadState);
   bool replayOK = false;
   if(g_killed)
   {
      Log_Write(LOG_ERROR, "HALT", "永久停机标志有效（回撤下线）：只读模式，不交易；残留持仓/挂单会被平掉。复位方法：InpResetHaltSwitch=true 重新加载一次");
      replayOK = Scan_ReplayCore(false);
   }
   else if(g_state == ST_SCAN && !g_wave.valid) { Scan_ReplayHistory(); replayOK = g_indReady; }
   else replayOK = Scan_ReplayCore(false);
   if(!replayOK) return Init_Abort(INIT_FAILED, "历史 K 线不足，无法预热指标");
   if(g_state == ST_ARMED) Recover_RevalidateArmed();           // 复核作废条件（停机期间的 K 线）
   g_lastBarTime = iTime(_Symbol, InpTimeframe, 0);
   Store_SaveAll();
   //--- 12) 图表与 INIT 日志
   Init_LogSummary();
   if(g_wave.valid) Draw_Wave(g_wave);
   if(!g_isTester) EventSetTimer(10);           // 只用于刷新实例锁心跳（休市没有 tick 时也保持存活）
   g_initOK = true;
   Draw_Panel();
   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| 事件：OnTick（第 9.2 节）                                        |
//| 扫描与挂单变更只在新 K 线；成交、止损、止盈、熔断在每个 tick     |
//+------------------------------------------------------------------+
void OnTick()
{
   if(!g_initOK) return;
   Lock_Heartbeat();
   if(!Util_RefreshTick()) return;
   datetime now = TimeCurrent();
   if(now != g_lastPanelTime)
   {
      g_lastPanelTime = now;
      Draw_Panel();                             // 每秒最多一次
   }
   //--- 永久停机：只把残留持仓/挂单平掉
   if(g_killed)
   {
      if(g_closing || g_wave.valid) Exit_CloseAll(END_DRAWDOWN_KILL, "killed");
      else
      {
         ulong kp[], ko[];
         if(Pos_Collect(kp) > 0 || Ord_Collect(ko) > 0) Exit_CloseAll(END_DRAWDOWN_KILL, "killed");
      }
      return;
   }
   //--- 熔断（每个 tick）
   Guard_CircuitCheck();
   //--- 新 K 线：先喂指标，再做任何判断；每根新收盘 K 线只喂一次（只用已收盘 K 线）
   datetime bar0 = iTime(_Symbol, InpTimeframe, 0);
   bool newBar = (bar0 > 0 && bar0 != g_lastBarTime);
   if(newBar)
   {
      g_lastBarTime = bar0;
      Ind_SyncToBar1();
      if(g_tzState == -1) Tz_InitSelfCheck();
   }
   if(g_killed) return;                         // 本 tick 刚触发下线：Guard_CircuitCheck 已发起整组平仓
   //--- 整组平仓/撤单未完成：只重试，不做别的
   if(g_closing)
   {
      Exit_CloseAll(g_closeReason, g_closeMsg);
      return;
   }
   //--- 周五平仓 / 重大数据前平仓（按服务器时间每分钟重算一次）
   datetime slot = (datetime)(now - (long)now % 60);
   if(slot != g_minSlot)
   {
      g_minSlot = slot;
      g_minFriFlat = Guard_FridayFlatDue();
      g_minNewsLead = false;
      if(News_FilterActive()) g_minNewsLead = (News_ImminentEvent(Tz_ServerToUtc(now), InpNewsFlattenLeadMin * 60) > 0);
   }
   if(g_minFriFlat && g_wave.valid)
   {
      Log_Write(LOG_INFO, "WEEKEND", "周五纽约 " + Util_I(InpFridayFlatNY) + " 起必须空仓：整组平仓并撤销挂单");
      Exit_CloseAll(END_WEEKEND, "friday flat");
      return;
   }
   if(g_minNewsLead && g_state == ST_IN_POSITION)
   {
      if(News_FlattenDue())
      {
         Log_Write(LOG_INFO, "NEWS", "重大数据前 " + Util_I(InpNewsFlattenLeadMin) + " 分钟：整组平仓（NEWS_FLATTEN）");
         Exit_CloseAll(END_NEWS_FLAT, "news flatten");
         return;
      }
      if(InpNewsPosAction == NEWS_BE) News_ApplyBE();
   }
   //--- 启动重放留下的「已布防未成交」波段：第一个 tick 复核后实际挂出
   if(g_replayPending) Replay_CommitPending(newBar);
   //--- 状态机
   if(g_state == ST_SCAN)
   {
      if(newBar) Arm_Try();
   }
   else if(g_state == ST_ARMED) State_Armed(newBar);
   else if(g_state == ST_IN_POSITION) State_InPosition(newBar);
}

//+------------------------------------------------------------------+
//| 事件：OnTimer —— 只刷新实例锁心跳，不做任何交易动作              |
//+------------------------------------------------------------------+
void OnTimer()
{
   if(!g_initOK) return;
   Lock_Heartbeat();
}

//+------------------------------------------------------------------+
//| 事件：OnDeinit（第 9.3 节）                                      |
//| 提醒：EA 被移除时不自动平仓。持仓靠服务器端 SL/TP 保护；         |
//| 需要离场请先手动平仓再卸载。周五平仓必须在 EA 仍运行时完成。     |
//| 这里故意不做市价平仓，避免误卸载导致离场。                       |
//| 本 EA 没有创建任何指标句柄，所以这里没有句柄需要释放。          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   if(g_initOK)
   {
      // 启动重放留下、还没来得及在第一个 tick 实际挂出的波段：撤回「已用」标记，下次启动重新评估
      if(g_replayPending) Wave_UnmarkHighUsed(g_replayWave.endTime, g_replayWave.dir);
      g_replayPending = false;
      Store_SaveAll();
      ulong dp[], dord[];
      int np = Pos_Collect(dp);
      int no = Ord_Collect(dord);
      if(np > 0 || no > 0)
         Log_Warn("INIT", "EA 卸载（原因 " + Util_I(reason) + "）：仍有持仓 " + Util_I(np) + " 张、挂单 " + Util_I(no) + " 张，不自动平仓；持仓靠服务器端 SL/TP 保护，挂单请人工处理");
      else Log_Write(LOG_INFO, "INIT", "EA 卸载（原因 " + Util_I(reason) + "），状态已保存");
   }
   Lock_Release();
   if(reason == REASON_REMOVE || reason == REASON_CHARTCLOSE || reason == REASON_CLOSE)
   {
      if(g_panelEnabled) Comment("");
      if(reason == REASON_REMOVE && g_drawEnabled) Draw_Clear();
   }
   if(g_logHandle != INVALID_HANDLE)
   {
      FileClose(g_logHandle);
      g_logHandle = INVALID_HANDLE;
   }
   g_initOK = false;
}
