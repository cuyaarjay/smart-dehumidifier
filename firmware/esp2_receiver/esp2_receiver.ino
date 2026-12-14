/*
  Smart Dehumidifier — ESP 2 (Receiver / Main controller)        firmware esp2-main 2.0
  Thesis: MS Electronics Engineering, Bulacan State University (M. Factor)
  -------------------------------------------------------------------------
  Board: ESP32 Dev Module (Arduino core 3.x).  Serial Monitor 115200 baud (bench only).

  Wiring
    DS3231 RTC   VCC 3V3   GND GND   SDA GPIO21   SCL GPIO22   (32K, SQW not used)
    OLED         VCC 3V3   GND GND   SDA GPIO21   SCL GPIO22   (SSD1306 128x64, 0x3C)
    SD module    3.3V 3V3  GND GND   CS GPIO5  SCK GPIO18  MOSI GPIO23  MISO GPIO19  (5V pin not used)
    Relay        VCC 5V    GND GND   IN <- red LED long leg; LED short leg -> GPIO26 (RELAY_ACTIVE_LOW true)
    Relay contacts: wall L -> fuse -> COM, NO -> outlet L  (outlet N and Earth straight from the wall)

  What it does
    - Receives one reading per minute from ESP 1 over ESP-NOW (long-range mode) and ACKs it.
      Readings ESP 1 could not deliver (link drop) arrive later as "backfill" and are filed
      at their real time, so the minute-by-minute log has no gaps.
    - Hysteresis control of the dehumidifier (thresholds set from the app, default 60/55).
      Modes AUTO / OFF (baseline) / ON (manual). Safety OFF if ESP 1 is silent for 180 s.
    - Log: one row per minute in daily files on the SD card
          /data/YYYY-MM/YYYY-MM-DD.csv     /events/YYYY-MM/YYYY-MM-DD.csv
      plus /log.csv and /events.csv (all days). Without an SD card the same files go to the
      internal flash and are moved to the card when it is inserted.
    - The last 24 h are reloaded from the files at boot (a reset loses nothing).
    - Everything is controlled from the phone app over the hotspot "SmartDehum-ESP32".
      Changing anything needs the admin password (default admin1234, change it in the app).
*/
#include <WiFi.h>
#include <WebServer.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <esp_task_wdt.h>
#include <LittleFS.h>
#include <SD.h>
#include <SPI.h>
#include <Wire.h>
#include <Preferences.h>
#include <U8g2lib.h>
#include <time.h>
#include <sys/time.h>
#include <stdarg.h>

// =====================================================================
//                    SETTINGS  —  YOU CAN CHANGE THESE
//   Thresholds, password and cloud keys are set from the phone app (admin);
//   the values below are only the defaults for a brand-new board.
// =====================================================================

// ---------------- 1. HUMIDITY THRESHOLDS (defaults; change them in the app) ----------------
//    RH_ON |------------------  at or ABOVE this -> dehumidifier turns ON
//          |      (gap: the relay keeps its current state in here)
//   RH_OFF |------------------  at or BELOW this -> dehumidifier turns OFF
//   Study default (DepEd comfort band 40-60 % RH):  ON at 60 %, OFF at 55 %.
const float DEF_RH_ON  = 60.0f;
const float DEF_RH_OFF = 55.0f;
const char* DEF_ADMIN_PASS = "admin1234";

// ---------------- 2. RELAY TIMING ----------------
const uint32_t MIN_SWITCH_S   = 180;   // shortest time between two relay changes (3 min compressor protection)
const uint32_t LINK_TIMEOUT_S = 180;   // no reading from ESP 1 for this long -> relay OFF (safety)

// ---------------- 3. RELAY MODULE TYPE ----------------
//   false = ACTIVE HIGH : GPIO26 HIGH turns the relay ON  (optocoupler module / NPN transistor)
//   true  = ACTIVE LOW  : GPIO26 LOW  turns the relay ON  (HW-307 + LED in series)
#define RELAY_ACTIVE_LOW true

// ---------------- 4. SENSOR CALIBRATION ----------------
//   Set from the app (Settings > Sensor calibration), stored on ESP 2:
//   RH = gain x RH_raw + offset      T = T_raw + offset
//   Every change is logged as a CALIBRATION event; the raw DHT22 values are always logged too.
//   Default: side-by-side video test of 10 Dec 2026 against the standalone hygrometer
//   (7 pairs, DHT22 read on average 7.4 % RH higher; temperature agreed) -> RH = raw - 7.4.
const float DEF_CAL_RH_GAIN = 1.0f, DEF_CAL_RH_OFF = -7.4f, DEF_CAL_T_OFF = 0.0f;

// ---------------- 5. RADIO ----------------
#define LONG_RANGE 0       // 1 = ESP-NOW long-range mode (must match ESP 1). 0: phones connect reliably

// ---------------- 6. HOTSPOT ----------------
const char*   AP_SSID    = "SmartDehum-ESP32";   // ESP 1 looks for this name!
const char*   AP_PASS    = "dehumidify";
const uint8_t AP_CHANNEL = 1;

// ---------------- 7. PINS ----------------
#define RELAY_PIN   26
#define SD_CS       5
#define I2C_SDA     21
#define I2C_SCL     22

const char* TZ_PH = "PHT-8";
const char* FW    = "esp2-main 2.5";
// ----------------------------------------------------------------------

const uint32_t MAGIC = 0x32484453;     // "SDH2" — must match ESP 1 (esp1-tx 2.x)
enum : uint8_t { MSG_READING = 1, MSG_ACK = 2 };
enum : uint8_t { FLAG_BACKFILL = 1, FLAG_TIME = 2, FLAG_POWERON = 4 };
enum : uint8_t { CMD_NONE = 0, CMD_REPAIR = 1, CMD_RESTART = 2, CMD_RESCAN = 3 };
struct __attribute__((packed)) ReadingMsg {
  uint32_t magic; uint8_t type; uint8_t node; uint8_t flags;
  uint32_t seq; uint32_t epoch; float rh; float temp; uint8_t sensorOk;
  uint32_t uptimeS; uint32_t bootCount; uint32_t readsOk; uint32_t readsFail;
  uint16_t buffered; uint8_t channel; uint8_t fwMajor; uint8_t fwMinor;
};
struct __attribute__((packed)) AckMsg {
  uint32_t magic; uint8_t type; uint32_t seq; uint32_t recEpoch; uint8_t relay; uint32_t epoch; uint8_t cmd;
};

enum Mode : uint8_t { MODE_AUTO = 0, MODE_OFF = 1, MODE_ON = 2 };
const char* MODE_NAME[] = { "AUTO", "OFF", "ON" };

WebServer server(80);
Preferences prefs;
size_t cloudPending();
void pruneFlash();
void reloadHistory();
U8G2_SSD1306_128X64_NONAME_F_HW_I2C oled(U8G2_R0, U8X8_PIN_NONE);

// ---------------- settings kept in flash (Preferences) ----------------
float  rhOn = DEF_RH_ON, rhOff = DEF_RH_OFF;
float  calRhGain = DEF_CAL_RH_GAIN, calRhOff = DEF_CAL_RH_OFF, calTOff = DEF_CAL_T_OFF;
bool   pendingCalEvent = false;
String adminPass, tsChannel, tsWrite, tsRead;
uint32_t cloudOffset = 0, cloudLastUpload = 0, cloudLastRows = 0;

// ---------------- ESP-NOW inbox (filled in the Wi-Fi task) ----------------
const int QN = 24;
ReadingMsg qMsg[QN]; uint8_t qMac[QN][6]; int qRssi[QN];
volatile int qHead = 0, qTail = 0;
volatile uint8_t pendingCmd = CMD_NONE;

// ---------------- state ----------------
uint8_t  esp1Mac[6]; bool esp1Known = false; int esp1Rssi = 0;
uint32_t esp1Seq = 0, esp1Packets = 0, esp1Backfilled = 0, esp1ReadsOk = 0, esp1ReadsFail = 0, esp1Uptime = 0;
uint32_t esp1Boots = 0; uint16_t esp1Buffered = 0; uint8_t esp1Channel = 0; String esp1Fw = "";
float    liveRh = NAN, liveT = NAN, rawRh = NAN, rawT = NAN, prevRh = NAN;
uint32_t liveMs = 0, lastPacketMs = 0, linkLostMs = 0;
bool     linkOk = false, sensorOk = false, sensorFailLogged = false;
bool     relayOn = false; uint32_t relayChangedMs = 0, relaySwitches = 0;
Mode     mode = MODE_AUTO;
bool     rtcOk = false, oledOk = false, sdOk = false, fsOk = false;
String   timeSource = "none", serialLine, resetReason;
uint32_t lastSdTry = 0, lastRtcSync = 0, lastPhoneSync = 0, lastOled = 0, printedLines = 0;
uint32_t recordsTotal = 0, rowsToday = 0;
bool     clockWarned = false, cloudFullWarned = false;

// one slot per minute of the last 24 h (index = epoch minute % 1440)
struct Slot { uint32_t m; float rh; float t; uint8_t relay; };
const int NS = 1440;
Slot slots[NS];
struct MinState { uint32_t m; uint8_t relay; uint8_t mode; };
MinState minState[NS];

// ------------------------------ console (Serial + app) ------------------------------
const int CON_N = 150, CON_W = 110;
char conBuf[CON_N][CON_W]; uint32_t conTotal = 0;
String conPartial;

void conPush(const String& line) {
  strncpy(conBuf[conTotal % CON_N], line.c_str(), CON_W - 1);
  conBuf[conTotal % CON_N][CON_W - 1] = 0;
  conTotal++;
}

// Prints to Serial and keeps the text for the app's Console page.
void say(const char* fmt, ...) {
  char b[256];
  va_list ap; va_start(ap, fmt); vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
  Serial.print(b);
  for (const char* p = b; *p; p++) {
    if (*p == '\n') { conPush(conPartial); conPartial = ""; }
    else if (*p != '\r') conPartial += *p;
  }
}

// ------------------------------ time ----------------------------------
bool timeValid() { return time(nullptr) > 1700000000; }

// Clock protection: rows are saved only when the clock is confirmed — by the phone, by ESP 1
// (whose time always comes from a confirmed ESP 2), or by an RTC time that is not older than
// the last saved row. Until then readings and events are held in RAM and saved with the right
// time afterwards (time = confirmed now - age), so a wrong RTC date can never create wrong files.
bool     clockTrusted = false;
uint32_t lastSavedT = 0, lastSavedPersisted = 0;
struct HeldRow { uint32_t ms; float rh, tc, rRh, rT; };
const int HELD_N = 720;                                  // 12 h of one-per-minute readings
HeldRow  heldRows[HELD_N]; int heldRowN = 0;
struct HeldEv { uint32_t ms; String ev, detail; float rh; };
const int HELD_EV_N = 40;
HeldEv   heldEv[HELD_EV_N]; int heldEvN = 0;
int64_t nowMs() { struct timeval tv; gettimeofday(&tv, nullptr); return (int64_t)tv.tv_sec * 1000 + tv.tv_usec / 1000; }
String fmtT(time_t n, const char* f) { struct tm t; localtime_r(&n, &t); char b[40]; strftime(b, sizeof b, f, &t); return b; }
String fmtTime(const char* f) { return timeValid() ? fmtT(time(nullptr), f) : String(""); }
String stamp() { return fmtTime("%Y-%m-%d %H:%M:%S"); }
String prettyNow() { return timeValid() ? fmtTime("%Y-%m-%d %a %H:%M:%S PHT") : String("clock not set"); }

uint8_t bcd2(uint8_t v) { return (v >> 4) * 10 + (v & 15); }
uint8_t tobcd(uint8_t v) { return ((v / 10) << 4) | (v % 10); }
bool i2cPresent(uint8_t a) { Wire.beginTransmission(a); return Wire.endTransmission() == 0; }
String i2cFound;

void i2cScan() {
  i2cFound = "";
  for (uint8_t a = 1; a < 127; a++) if (i2cPresent(a)) { char b[8]; snprintf(b, sizeof b, " 0x%02X", a); i2cFound += b; }
  say("I2C scan (SDA 21, SCL 22): %s\n", i2cFound.length() ? i2cFound.c_str() : " nothing answered");
}

time_t rtcRead(bool* stopped = nullptr) {
  Wire.beginTransmission(0x68); Wire.write(0x00);
  if (Wire.endTransmission() != 0 || Wire.requestFrom(0x68, 7) != 7) return 0;
  uint8_t r[7]; for (auto& b : r) b = Wire.read();
  struct tm t = {};
  t.tm_sec = bcd2(r[0] & 0x7F); t.tm_min = bcd2(r[1]); t.tm_hour = bcd2(r[2] & 0x3F);
  t.tm_mday = bcd2(r[4]); t.tm_mon = bcd2(r[5] & 0x1F) - 1; t.tm_year = bcd2(r[6]) + 100;
  if (stopped) {
    Wire.beginTransmission(0x68); Wire.write(0x0F); Wire.endTransmission();
    Wire.requestFrom(0x68, 1); *stopped = Wire.read() & 0x80;
  }
  return mktime(&t);
}

void rtcWrite(time_t e) {
  struct tm t; localtime_r(&e, &t);
  Wire.beginTransmission(0x68); Wire.write(0x00);
  Wire.write(tobcd(t.tm_sec)); Wire.write(tobcd(t.tm_min)); Wire.write(tobcd(t.tm_hour));
  Wire.write(tobcd(t.tm_wday + 1)); Wire.write(tobcd(t.tm_mday)); Wire.write(tobcd(t.tm_mon + 1));
  Wire.write(tobcd(t.tm_year - 100));
  Wire.endTransmission();
  Wire.beginTransmission(0x68); Wire.write(0x0F); Wire.write(0x00); Wire.endTransmission();
}

void setClockMs(int64_t ms, const String& src) {
  struct timeval tv = { (time_t)(ms / 1000), (suseconds_t)((ms % 1000) * 1000) };
  settimeofday(&tv, nullptr);
  timeSource = src;
  if (rtcOk && src != "rtc") rtcWrite(tv.tv_sec + (tv.tv_usec >= 500000 ? 1 : 0));
}

void rtcSync(bool boot) {
  if (!rtcOk) return;
  if (!boot && !clockTrusted) return;
  bool stopped = false;
  time_t r = rtcRead(&stopped);
  if (r < 1700000000 || stopped) { if (boot) say("RTC: time not set yet (or its battery ran out) - waiting for ESP 1 or the app\n"); return; }
  if (boot) {
    clockTrusted = !lastSavedT || r + 300 >= (time_t)lastSavedT;
    if (!clockTrusted)
      say("RTC: %s is OLDER than the last saved row %s - not trusted; readings are held until ESP 1 or the app confirms the time\n",
          fmtT(r, "%Y-%m-%d %H:%M").c_str(), fmtT(lastSavedT, "%Y-%m-%d %H:%M").c_str());
  }
  if (!boot && millis() - lastPhoneSync < 600000UL) return;
  if (!timeValid() || labs((long)(time(nullptr) - r)) >= 2) {
    setClockMs((int64_t)r * 1000, "rtc");
    if (boot) say("RTC: clock loaded  %s\n", prettyNow().c_str());
  }
}

// ------------------------------ files ----------------------------------
const char* LOG_HEADER = "timestamp,uptime_s,rh_percent,temp_c,rh_raw,temp_raw,samples,time_source,relay,relay_on_pct,mode,link,source";
const char* EVT_HEADER = "timestamp,uptime_s,event,rh_percent,detail";
const char* CLOUDQ = "/cloudq.csv";             // rows waiting for the phone to upload to ThingSpeak (flash)
const size_t CLOUDQ_MAX = 600000;

String dayPath(const char* root, time_t t) { return String(root) + fmtT(t, "/%Y-%m/%Y-%m-%d.csv"); }

void ensureDirs(fs::FS& fs, const String& path) {      // "/data/2026-12/2026-12-09.csv"
  int a = path.indexOf('/', 1), b = path.lastIndexOf('/');
  String d1 = path.substring(0, a), d2 = path.substring(0, b);
  if (!fs.exists(d1)) fs.mkdir(d1);
  if (!fs.exists(d2)) fs.mkdir(d2);
}

bool appendTo(fs::FS& fs, const String& path, const char* header, const String& line) {
  if (path.indexOf('/', 1) > 0) ensureDirs(fs, path);
  bool isNew = !fs.exists(path);
  File f = fs.open(path, FILE_APPEND);
  if (!f) return false;
  if (isNew && header) f.println(header);
  size_t n = f.println(line);
  f.close();
  return n > 0;
}

bool sdAlive() {
  if (!sdOk) return false;
  File r = SD.open("/");
  if (!r) { sdOk = false; say("SD card removed - saving to internal flash\n"); return false; }
  r.close(); return true;
}

// Data row or event: SD (daily file + all-days file) if a card is in, otherwise internal flash.
void storeLine(const char* root, const char* master, const char* header, time_t t, const String& line) {
  String p = dayPath(root, t);
  if (sdAlive() && appendTo(SD, p, header, line)) { appendTo(SD, master, header, line); return; }
  if (fsOk) {
    if (LittleFS.usedBytes() > LittleFS.totalBytes() * 0.85) pruneFlash();
    appendTo(LittleFS, p, header, line);
  }
}

void rmTree(fs::FS& fs, const String& path) {
  File d = fs.open(path);
  if (!d) return;
  if (!d.isDirectory()) { d.close(); fs.remove(path); return; }
  File e = d.openNextFile();
  while (e) {
    String p = path + "/" + String(e.name()).substring(String(e.name()).lastIndexOf('/') + 1);
    bool dir = e.isDirectory(); e.close();
    if (dir) rmTree(fs, p); else fs.remove(p);
    e = d.openNextFile();
  }
  d.close(); fs.rmdir(path);
}

// Oldest daily data file in flash (by name) is deleted when the flash fills up.
void pruneFlash() {
  File d = LittleFS.open("/data");
  if (!d) return;
  String oldest;
  File m = d.openNextFile();
  while (m) {
    if (m.isDirectory()) {
      String mp = "/data/" + String(m.name()).substring(String(m.name()).lastIndexOf('/') + 1);
      File f = m.openNextFile();
      while (f) {
        String fp = mp + "/" + String(f.name()).substring(String(f.name()).lastIndexOf('/') + 1);
        if (!oldest.length() || fp < oldest) oldest = fp;
        f.close(); f = m.openNextFile();
      }
    }
    m.close(); m = d.openNextFile();
  }
  d.close();
  if (oldest.length()) { LittleFS.remove(oldest); say("Flash nearly full - deleted %s\n", oldest.c_str()); }
}

// Files saved in flash while there was no SD card are appended to the card, then removed.
void moveFlashToSd() {
  int moved = 0;
  for (const char* root : { "/data", "/events" }) {
    File d = LittleFS.open(root);
    if (!d) continue;
    std::vector<String> files;
    File m = d.openNextFile();
    while (m) {
      if (m.isDirectory()) {
        String mp = String(root) + "/" + String(m.name()).substring(String(m.name()).lastIndexOf('/') + 1);
        File f = m.openNextFile();
        while (f) { files.push_back(mp + "/" + String(f.name()).substring(String(f.name()).lastIndexOf('/') + 1)); f.close(); f = m.openNextFile(); }
      }
      m.close(); m = d.openNextFile();
    }
    d.close();
    bool data = !strcmp(root, "/data");
    for (auto& p : files) {
      File f = LittleFS.open(p, FILE_READ);
      if (!f) continue;
      f.readStringUntil('\n');                        // header
      while (f.available()) {
        String line = f.readStringUntil('\n'); line.trim();
        if (!line.length()) continue;
        appendTo(SD, p, data ? LOG_HEADER : EVT_HEADER, line);
        appendTo(SD, data ? "/log.csv" : "/events.csv", data ? LOG_HEADER : EVT_HEADER, line);
        esp_task_wdt_reset();
      }
      f.close(); LittleFS.remove(p); moved++;
    }
    rmTree(LittleFS, root);
  }
  if (moved) say("Moved %d day file(s) from internal flash to the SD card\n", moved);
}

void trySd() {
  lastSdTry = millis();
  SD.end();
  sdOk = SD.begin(SD_CS) && SD.cardType() != CARD_NONE;
  if (sdOk) say("SD card: OK, %llu MB, %llu MB free\n", SD.cardSize() / 1048576ULL, (SD.totalBytes() - SD.usedBytes()) / 1048576ULL);
}

void logEvent(const char* ev, const String& detailIn = "") {
  String detail = detailIn; detail.replace(",", ";");
  say("%s  EVENT %s %s\n", timeValid() && clockTrusted ? stamp().c_str() : "(clock not confirmed)", ev, detail.c_str());
  if (!timeValid() || !clockTrusted) {                  // saved with the right time once the clock is confirmed
    if (heldEvN < HELD_EV_N) heldEv[heldEvN++] = { millis(), String(ev), detail, liveRh };
    return;
  }
  String line = stamp() + "," + String(millis() / 1000) + "," + ev + "," +
                (isnan(liveRh) ? String("") : String(liveRh, 1)) + "," + detail;
  storeLine("/events", "/events.csv", EVT_HEADER, time(nullptr), line);
}

// ------------------------------ relay ---------------------------------
void relayWrite(bool on) { digitalWrite(RELAY_PIN, (on ^ RELAY_ACTIVE_LOW) ? HIGH : LOW); }

void setRelay(bool on, const String& why) {
  if (on == relayOn) return;
  relayOn = on; relayChangedMs = millis(); relaySwitches++;
  relayWrite(on);
  logEvent(on ? "RELAY_ON" : "RELAY_OFF", why);
}

bool     testing = false, testOut = false;
int      testSteps = 0;
uint32_t testIntervalMs = 1000, testLastMs = 0;

void stopRelayTest(const char* why) {
  if (!testing) return;
  testing = false; testSteps = 0;
  relayWrite(relayOn);
  logEvent("RELAY_TEST_END", why);
}

void startRelayTest(int cycles, uint32_t intervalMs) {
  cycles = constrain(cycles, 1, 20);
  intervalMs = constrain(intervalMs, 500UL, 10000UL);
  testing = true; testOut = relayOn; testSteps = cycles * 2;
  testIntervalMs = intervalMs; testLastMs = millis() - intervalMs;
  logEvent("RELAY_TEST", String(cycles) + " cycles x " + String(intervalMs / 1000.0f, 1) + " s");
}

void runRelayTest() {
  if (!testing || millis() - testLastMs < testIntervalMs) return;
  testLastMs = millis();
  if (testSteps <= 0) { stopRelayTest("done"); return; }
  testOut = !testOut; testSteps--;
  relayWrite(testOut);
  say("  relay test: %s  (%d steps left)\n", testOut ? "ON  click" : "OFF click", testSteps);
}

void control() {
  if (testing) return;
  bool fresh = sensorOk && liveMs && millis() - liveMs < LINK_TIMEOUT_S * 1000UL;
  if (linkOk && !fresh) {
    linkOk = false; linkLostMs = millis();
    logEvent("LINK_LOST", "no reading from ESP 1 for " + String(LINK_TIMEOUT_S) + " s; last RSSI " + String(esp1Rssi) + " dBm");
  }
  if (mode == MODE_OFF) { setRelay(false, "mode OFF"); return; }
  if (mode == MODE_ON)  { setRelay(true, "mode ON"); return; }
  if (!fresh) { setRelay(false, "no fresh reading (safety)"); return; }
  bool canSwitch = relaySwitches == 0 || millis() - relayChangedMs >= MIN_SWITCH_S * 1000UL;
  if (!relayOn && liveRh >= rhOn && canSwitch)  setRelay(true,  "RH " + String(liveRh, 1) + " >= " + String(rhOn, 0));
  if (relayOn && liveRh <= rhOff && canSwitch)  setRelay(false, "RH " + String(liveRh, 1) + " <= " + String(rhOff, 0));
}

void setMode(Mode m) {
  stopRelayTest("mode changed");
  if (m == mode) return;
  mode = m; prefs.putUChar("mode", m);
  logEvent("MODE", MODE_NAME[m]);
  control();
}

// ------------------------------ ESP-NOW -------------------------------
String macStr(const uint8_t* m) {
  char b[18]; snprintf(b, sizeof b, "%02X:%02X:%02X:%02X:%02X:%02X", m[0], m[1], m[2], m[3], m[4], m[5]); return b;
}

void ensurePeer(const uint8_t* mac) {
  if (esp_now_is_peer_exist(mac)) return;
  esp_now_peer_info_t p = {};
  memcpy(p.peer_addr, mac, 6);
  p.channel = 0; p.ifidx = WIFI_IF_AP; p.encrypt = false;
  esp_now_add_peer(&p);
#if LONG_RANGE
  esp_now_rate_config_t rc = {};
  rc.phymode = WIFI_PHY_MODE_LR; rc.rate = WIFI_PHY_RATE_LORA_250K;
  esp_now_set_peer_rate_config(mac, &rc);
#endif
}

// Wi-Fi task: queue the reading and ACK at once (ESP 1 waits only a few hundred ms).
void onRecv(const esp_now_recv_info_t* info, const uint8_t* data, int len) {
  if (len != sizeof(ReadingMsg)) return;
  ReadingMsg m; memcpy(&m, data, sizeof m);
  if (m.magic != MAGIC || m.type != MSG_READING) return;
  int n = (qHead + 1) % QN;
  if (n == qTail) return;                         // inbox full: no ACK, ESP 1 will resend
  memcpy(&qMsg[qHead], &m, sizeof m);
  memcpy(qMac[qHead], info->src_addr, 6);
  qRssi[qHead] = info->rx_ctrl ? info->rx_ctrl->rssi : 0;
  qHead = n;
  if (!esp_now_is_peer_exist(info->src_addr)) return;   // new ESP 1: loop() adds it; its next send gets an ACK
  uint8_t cmd = CMD_NONE;
  if (!(m.flags & FLAG_BACKFILL)) { cmd = pendingCmd; pendingCmd = CMD_NONE; }
  AckMsg a = { MAGIC, MSG_ACK, m.seq, m.epoch, (uint8_t)(relayOn ? 1 : 0),
               timeValid() && clockTrusted ? (uint32_t)time(nullptr) : 0, cmd };   // never pass an unconfirmed time to ESP 1
  esp_now_send(info->src_addr, (uint8_t*)&a, sizeof a);
}

const char* zoneOf(float rh) { return rh < 40 ? "DRY <40%" : (rh <= 60 ? "OK 40-60%" : "HUMID >60%"); }

void printReading(time_t t, bool backfill) {
  if (printedLines % 20 == 0) {
    say("\nDate        Time (PHT)  RH %%   Temp C  Zone        Dehumidifier  Link\n");
    say("----------  --------    -----  ------  ----------  ------------  ----------------\n");
  }
  printedLines++;
  say("%-10s  %-8s    %5.1f  %6.1f  %-10s  %-3s (%-4s)    %s %d dBm\n",
      fmtT(t, "%Y-%m-%d").c_str(), fmtT(t, "%H:%M:%S").c_str(), liveRh, liveT, zoneOf(liveRh),
      relayOn ? "ON" : "OFF", MODE_NAME[mode], backfill ? "backfill" : "ESP 1", esp1Rssi);
}

// One row per minute. Returns false if that minute is already saved.
bool storeReading(time_t t, float rh, float tc, float rRh, float rT, bool backfill) {
  static bool warned = false;
  if (!clockTrusted) return false;
  if ((lastSavedT && t + 4 * 3600 < (time_t)lastSavedT) || t > time(nullptr) + 120) {   // impossible time: never save
    if (!warned) { warned = true; logEvent("TIME_REJECTED", "row time " + fmtT(t, "%Y-%m-%d %H:%M") + " is not plausible; not saved"); }
    return false;
  }
  uint32_t m = t / 60; int k = m % NS;
  if (slots[k].m == m) return false;
  if ((uint32_t)t > lastSavedT) {
    lastSavedT = t;
    if (lastSavedT - lastSavedPersisted >= 600) { lastSavedPersisted = lastSavedT; prefs.putUInt("lastT", lastSavedT); }
  }
  uint8_t rel = relayOn, md = mode;
  if (backfill) { rel = minState[k].m == m ? minState[k].relay : 0; md = minState[k].m == m ? minState[k].mode : mode; }
  slots[k] = { m, rh, tc, rel };
  recordsTotal++; rowsToday++;
  char b[220];
  snprintf(b, sizeof b, "%s,%lu,%.1f,%.1f,%.1f,%.1f,1,%s,%s,%d,%s,%s,%s",
           fmtT(t, "%Y-%m-%d %H:%M:%S").c_str(), (unsigned long)(millis() / 1000), rh, tc, rRh, rT,
           timeSource.c_str(), rel ? "ON" : "OFF", rel ? 100 : 0, MODE_NAME[md],
           backfill ? "LOST" : "OK", backfill ? "backfill" : "live");
  storeLine("/data", "/log.csv", LOG_HEADER, t, b);
  // cloud queue (the phone uploads it to ThingSpeak when it has internet)
  if (fsOk) {
    File q = LittleFS.open(CLOUDQ, FILE_APPEND);
    if (q && q.size() < CLOUDQ_MAX) {
      q.printf("%lu,%.1f,%.1f,%.1f,%.1f,%d,%d,%d\n", (unsigned long)t, rh, tc, rRh, rT, rel, md, backfill ? 0 : 1);
    } else if (!cloudFullWarned) { cloudFullWarned = true; logEvent("CLOUD_QUEUE_FULL", "upload from the app to free it"); }
    if (q) q.close();
  }
  return true;
}

void holdReading(float rh, float tc, float rRh, float rT) {
  if (heldRowN == HELD_N) { memmove(heldRows, heldRows + 1, sizeof(HeldRow) * (HELD_N - 1)); heldRowN--; }
  heldRows[heldRowN++] = { millis(), rh, tc, rRh, rT };
}

// The clock is now confirmed: save everything that was held, with its real time.
void clockConfirmed(const char* src) {
  if (clockTrusted) return;
  clockTrusted = true;
  time_t now = time(nullptr); uint32_t ms = millis();
  say("Clock confirmed by %s: %s - saving %d held readings, %d held events\n", src, prettyNow().c_str(), heldRowN, heldEvN);
  reloadHistory();
  for (int i = 0; i < heldEvN; i++) {
    time_t t = now - (time_t)((ms - heldEv[i].ms) / 1000);
    String line = fmtT(t, "%Y-%m-%d %H:%M:%S") + "," + String(heldEv[i].ms / 1000) + "," + heldEv[i].ev + "," +
                  (isnan(heldEv[i].rh) ? String("") : String(heldEv[i].rh, 1)) + "," + heldEv[i].detail;
    storeLine("/events", "/events.csv", EVT_HEADER, t, line);
  }
  heldEvN = 0;
  for (int i = 0; i < heldRowN; i++) {
    time_t t = now - (time_t)((ms - heldRows[i].ms) / 1000);
    storeReading(t, heldRows[i].rh, heldRows[i].tc, heldRows[i].rRh, heldRows[i].rT, false);
    if ((i & 31) == 0) esp_task_wdt_reset();
  }
  heldRowN = 0;
  logEvent("CLOCK_CONFIRMED", String("by ") + src);
}

void handlePacket(const ReadingMsg& m, const uint8_t* mac, int rssi) {
  bool backfill = m.flags & FLAG_BACKFILL;
  ensurePeer(mac);
  if (!esp1Known || memcmp(mac, esp1Mac, 6) != 0) {
    memcpy(esp1Mac, mac, 6); esp1Known = true;
    prefs.putBytes("esp1", esp1Mac, 6);
    logEvent("ESP1_PAIRED", macStr(esp1Mac));
  }
  esp1Packets++; esp1Rssi = rssi; lastPacketMs = millis();
  esp1ReadsOk = m.readsOk; esp1ReadsFail = m.readsFail; esp1Uptime = m.uptimeS;
  esp1Buffered = m.buffered; esp1Channel = m.channel; esp1Fw = String(m.fwMajor) + "." + String(m.fwMinor);
  if (m.bootCount != esp1Boots) {     // ESP 1 counts its power-ons/resets
    if (esp1Boots) logEvent("ESP1_RESTARTED", "ESP 1 power-on or reset #" + String(m.bootCount));
    esp1Boots = m.bootCount;
  }
  if (!backfill) esp1Seq = m.seq;
  // ESP 1 only ever receives time from a confirmed ESP 2, so its time can confirm ours (e.g. after a bad RTC start)
  if (!clockTrusted && !backfill && (m.flags & FLAG_TIME) && m.epoch > 1700000000) {
    setClockMs((int64_t)m.epoch * 1000 + 1000, "esp1");
    clockConfirmed("ESP 1");
  }

  bool ok = m.sensorOk && !isnan(m.rh) && !isnan(m.temp);
  if (!ok) {
    if (!backfill) {
      if (!sensorFailLogged) { sensorFailLogged = true; logEvent("SENSOR_FAIL", "ESP 1 link OK but the DHT22 gave no reading; " + String(rssi) + " dBm"); }
      sensorOk = false; say("%s  ESP 1: DHT22 read failed - check its wiring\n", timeValid() ? stamp().c_str() : "--");
    }
    return;
  }
  // calibration (set from the app, recorded as a CALIBRATION event; raw values are logged too),
  // then rounded to 0.1 so the relay decision uses exactly the value that is shown and logged
  float rh = roundf(constrain(calRhGain * m.rh + calRhOff, 0.0f, 100.0f) * 10) / 10;
  float tc = roundf((m.temp + calTOff) * 10) / 10;
  time_t t = (m.flags & FLAG_TIME) && m.epoch > 1700000000 ? (time_t)m.epoch : (timeValid() ? time(nullptr) : 0);

  if (backfill) {
    esp1Backfilled++;
    if (t && clockTrusted && storeReading(t, rh, tc, m.rh, m.temp, true))
      say("%s  backfill from ESP 1: RH %.1f %%  T %.1f C\n", fmtT(t, "%Y-%m-%d %H:%M").c_str(), rh, tc);
    return;
  }
  prevRh = liveRh;
  rawRh = m.rh; rawT = m.temp; liveRh = rh; liveT = tc; liveMs = millis(); sensorOk = true;
  if (sensorFailLogged) { sensorFailLogged = false; logEvent("SENSOR_OK", "DHT22 readings again"); }
  if (!linkOk) {
    linkOk = true;
    String d = "ESP 1 " + macStr(mac) + "; " + String(rssi) + " dBm";
    if (linkLostMs) d += "; back after " + String((millis() - linkLostMs) / 60000.0f, 1) + " min; " + String(m.buffered) + " readings buffered";
    logEvent("LINK_OK", d);
  }
  control();
  if (clockTrusted && t) {
    if (storeReading(t, rh, tc, m.rh, m.temp, false)) printReading(t, false);   // console shows saved rows only
  } else {
    holdReading(rh, tc, m.rh, m.temp);
    if (!clockWarned) {
      clockWarned = true;
      say("Clock not confirmed yet: readings are kept in memory and saved once ESP 1 or the app confirms the time\n");
    }
  }
}

// Relay/mode at the start of each minute (used to fill backfilled rows).
void tickMinute() {
  static uint32_t lastM = 0;
  if (!timeValid()) return;
  uint32_t m = time(nullptr) / 60;
  if (m == lastM) return;
  if (lastM && fmtT((time_t)lastM * 60, "%d") != fmtT((time_t)m * 60, "%d")) rowsToday = 0;
  lastM = m;
  minState[m % NS] = { m, (uint8_t)relayOn, (uint8_t)mode };
}

// ------------------------------ reload the last 24 h after a reset ------------------------------
time_t parseStamp(const char* s) {
  struct tm t = {}; int Y, M, D, h, mi, se;
  if (sscanf(s, "%d-%d-%d %d:%d:%d", &Y, &M, &D, &h, &mi, &se) != 6) return 0;
  t.tm_year = Y - 1900; t.tm_mon = M - 1; t.tm_mday = D; t.tm_hour = h; t.tm_min = mi; t.tm_sec = se;
  return mktime(&t);
}

// Splits a CSV line into up to n fields (in place).
int splitCsv(char* s, char** f, int n) {
  int c = 0; f[c++] = s;
  for (char* p = s; *p && c < n; p++) if (*p == ',') { *p = 0; f[c++] = p + 1; }
  return c;
}

int reloadFile(fs::FS& fs, const String& path, uint32_t fromM) {
  File f = fs.open(path, FILE_READ);
  if (!f) return 0;
  int n = 0; char buf[240];
  f.readStringUntil('\n');
  while (f.available()) {
    size_t len = f.readBytesUntil('\n', buf, sizeof buf - 1); buf[len] = 0;
    char* fl[14]; int c = splitCsv(buf, fl, 14);
    if (c < 9) continue;
    time_t t = parseStamp(fl[0]); if (!t) continue;
    uint32_t m = t / 60; if (m < fromM) continue;
    int k = m % NS;
    if (slots[k].m != m) { slots[k] = { m, (float)atof(fl[2]), (float)atof(fl[3]), (uint8_t)(!strncmp(fl[8], "ON", 2)) }; n++; }
    if ((n & 63) == 0) esp_task_wdt_reset();
  }
  f.close();
  return n;
}

void reloadHistory() {
  if (!timeValid() || !clockTrusted) return;
  time_t now = time(nullptr);
  uint32_t fromM = now / 60 - (NS - 1);
  int n = 0;
  for (time_t d : { now - 86400, now }) {
    String p = dayPath("/data", d);
    if (sdOk) n += reloadFile(SD, p, fromM);
    if (fsOk) n += reloadFile(LittleFS, p, fromM);
  }
  recordsTotal += n;
  say("History: %d readings of the last 24 h reloaded from the log files\n", n);
}

// ------------------------------ OLED (U8g2) ------------------------------
const int OX = 1, OW = 126;           // columns 0 and 127 are dead
float    shownRh = NAN, shownT = NAN;
uint32_t frame = 0;

void drawSignal(int x, int y) {
  int bars = !linkOk ? 0 : esp1Rssi > -70 ? 4 : esp1Rssi > -80 ? 3 : esp1Rssi > -88 ? 2 : 1;
  for (int i = 0; i < 4; i++) {
    int h = 2 + i * 2;
    if (i < bars) oled.drawBox(x + i * 3, y - h, 2, h);
    else if (linkOk || (frame / 4) % 2) oled.drawPixel(x + i * 3, y - 1);
  }
}

void drawSdIcon(int x, int y) {
  if (sdOk) { oled.drawBox(x, y + 2, 6, 6); oled.drawBox(x + 2, y, 4, 2); }
  else      { oled.drawFrame(x, y + 2, 6, 6); oled.drawFrame(x + 2, y, 4, 3); }
}

void drawFan(int cx, int cy, float a) {
  for (int k = 0; k < 3; k++) {
    float b = a + k * 2.0944f;
    oled.drawTriangle(cx, cy, cx + 5 * cosf(b), cy + 5 * sinf(b), cx + 5 * cosf(b + 0.7f), cy + 5 * sinf(b + 0.7f));
  }
  oled.setDrawColor(0); oled.drawPixel(cx, cy); oled.setDrawColor(1);
}

void drawTank(int x, int y, int w, int h, float rh) {
  oled.drawRFrame(x, y, w, h, 4);
  int inner = h - 4;
  int lvl = y + 2 + inner - (int)(inner * constrain(rh, 0.0f, 100.0f) / 100.0f);
  float ph = frame * 0.35f;
  for (int i = 2; i < w - 2; i++) {
    int wy = lvl + (int)roundf(1.6f * sinf(i * 0.42f + ph) + 0.8f * sinf(i * 0.9f - ph * 1.3f));
    wy = constrain(wy, y + 2, y + h - 3);
    oled.drawVLine(x + i, wy, y + h - 2 - wy);
  }
  int range = (y + h - 4) - (lvl + 3);
  if (relayOn && range > 4) {
    oled.setDrawColor(0);
    for (int b = 0; b < 3; b++) {
      int by = (y + h - 4) - (int)((frame * (1 + b % 2) + b * 11) % range);
      int bx = x + 6 + b * 7 + (int)(1.5f * sinf(frame * 0.3f + b));
      oled.drawCircle(bx, by, 1);
    }
    oled.setDrawColor(1);
  }
  for (float mark : { rhOn, rhOff }) {
    int ty = y + 2 + inner - (int)(inner * mark / 100.0f);
    oled.drawHLine(x - 3, ty, 2);
  }
}

void drawHeader(int ox) {
  oled.setFont(u8g2_font_6x10_tf);
  if (timeValid()) {
    time_t n = time(nullptr); struct tm t; localtime_r(&n, &t);
    char b[20];
    strftime(b, sizeof b, (t.tm_sec % 2) ? "%H:%M" : "%H %M", &t);
    oled.drawStr(ox + 1, 9, b);
    strftime(b, sizeof b, "%a %d", &t);
    oled.setFont(u8g2_font_5x7_tf);
    oled.drawStr(ox + 35, 8, b);
  } else oled.drawStr(ox + 1, 9, "--:--");
  drawSignal(ox + 104, 9);
  drawSdIcon(ox + 119, 1);
  for (int x = 0; x < OW; x += 3) oled.drawPixel(ox + x, 12);
}

void pageMain(int ox) {
  drawHeader(ox);
  char b[16];
  bool live = sensorOk && linkOk;
  if (live) {
    oled.setFont(u8g2_font_logisoso28_tn);
    snprintf(b, sizeof b, "%.1f", shownRh);
    oled.drawStr(ox + 1, 47, b);
    int w = oled.getStrWidth(b);
    oled.setFont(u8g2_font_helvB08_tf);
    oled.drawStr(ox + w + 4, 27, "%RH");
    oled.setFont(u8g2_font_5x7_tf);
    snprintf(b, sizeof b, "%.1f\xb0" "C", shownT);
    oled.drawStr(ox + w + 4, 47, b);
    drawTank(ox + 99, 15, 26, 37, shownRh);
  } else {
    int cx = ox + 108, cy = 34;
    oled.drawDisc(cx, cy, 2);
    for (int k = 0; k < 3; k++) {
      int r = (frame * 2 + k * 8) % 24;
      if (r > 3) oled.drawCircle(cx, cy, r, U8G2_DRAW_UPPER_LEFT | U8G2_DRAW_LOWER_LEFT);
    }
    oled.setFont(u8g2_font_helvB10_tf);
    bool heard = lastPacketMs && millis() - lastPacketMs < 90000UL;   // ESP 1 talks, but its sensor gave nothing
    oled.drawStr(ox + 1, 32, heard ? "Sensor error" : "Waiting for");
    oled.drawStr(ox + 1, 47, heard ? "check DHT22" : "ESP 1");
    for (int d = 0; d < (int)(frame / 4) % 4; d++) oled.drawBox(ox + 44 + d * 5, 45, 2, 2);
  }
  drawFan(ox + 6, 58, relayOn ? frame * 0.55f : 0.4f);
  oled.setFont(u8g2_font_6x10_tf);
  oled.drawStr(ox + 14, 63, relayOn ? "ON" : "OFF");
  int pw = oled.getStrWidth(MODE_NAME[mode]) + 6;
  oled.drawRBox(ox + 36, 54, pw, 10, 3);
  oled.setDrawColor(0); oled.drawStr(ox + 39, 63, MODE_NAME[mode]); oled.setDrawColor(1);
  if (live) {
    const char* z = shownRh < 40 ? "DRY" : shownRh <= 60 ? "OK" : "HUMID";
    oled.setFont(u8g2_font_5x7_tf);
    oled.drawStr(ox + 94 - oled.getStrWidth(z), 62, z);
  }
}

void drawOled() {
  if (!oledOk) return;
  frame++;
  float tRh = (sensorOk && linkOk) ? liveRh : NAN;
  if (isnan(shownRh)) { shownRh = tRh; shownT = liveT; }
  else if (!isnan(tRh)) { shownRh += (tRh - shownRh) * 0.18f; shownT += (liveT - shownT) * 0.18f; }
  oled.clearBuffer();
  oled.setClipWindow(OX, 0, OX + OW, 64);
  pageMain(OX);
  oled.sendBuffer();
}

void oledSplash() {
  if (!oledOk) return;
  for (int f = 0; f <= 24; f++) {
    oled.clearBuffer();
    oled.setClipWindow(OX, 0, OX + OW, 64);
    int cx = OX + 20, cy = 34;
    oled.drawCircle(cx, cy, 11);
    oled.drawLine(cx - 9, cy - 6, cx, cy - 22); oled.drawLine(cx + 9, cy - 6, cx, cy - 22);
    int lvl = cy + 11 - f;
    for (int y = max(lvl, cy - 10); y <= cy + 10; y++) {
      int dx = (int)sqrtf(max(0.0f, 100.0f - (y - cy) * (y - cy)));
      oled.drawHLine(cx - dx, y, 2 * dx + 1);
    }
    oled.setFont(u8g2_font_helvB10_tf);
    int tx = OX + 40 + max(0, 24 - f * 2) * 2;
    oled.drawStr(tx, 28, "Smart");
    oled.drawStr(tx, 44, "Dehumidifier");
    oled.setFont(u8g2_font_5x7_tf);
    if (f > 12) oled.drawStr(OX + 40, 60, FW);
    oled.sendBuffer();
    delay(35);
  }
  delay(400);
}

// ------------------------------ status / serial (bench) --------------------------------
void printStatus() {
  say("\nFirmware      %s   (last reset: %s)\n", FW, resetReason.c_str());
  say("Clock         %s  (source: %s)\n", prettyNow().c_str(), timeSource.c_str());
  say("RTC DS3231    %s\n", rtcOk ? "OK" : "NOT FOUND - check SDA 21, SCL 22, VCC 3V3");
  say("SD card       %s\n", sdOk ? "OK" : "none - saving to internal flash");
  say("OLED          %s\n", oledOk ? "OK" : "not connected");
  say("Hotspot       %s  ch %d  http://%s  phones: %d\n", AP_SSID, AP_CHANNEL, WiFi.softAPIP().toString().c_str(), WiFi.softAPgetStationNum());
  say("ESP 1         %s  link %s  RSSI %d dBm  packets %lu  backfilled %lu  buffered %u\n",
      esp1Known ? macStr(esp1Mac).c_str() : "not heard yet", linkOk ? "OK" : "LOST", esp1Rssi,
      (unsigned long)esp1Packets, (unsigned long)esp1Backfilled, esp1Buffered);
  say("Room          RH %s %%  Temp %s C   (DHT22 raw %s %% / %s C)\n", isnan(liveRh) ? "--" : String(liveRh, 1).c_str(),
      isnan(liveT) ? "--" : String(liveT, 1).c_str(), isnan(rawRh) ? "--" : String(rawRh, 1).c_str(), isnan(rawT) ? "--" : String(rawT, 1).c_str());
  say("Calibration   RH = %.3f x raw %c %.2f   T offset %+.2f C\n", calRhGain, calRhOff < 0 ? '-' : '+', fabsf(calRhOff), calTOff);
  say("Dehumidifier  %s  mode %s  (ON >= %.0f %%, OFF <= %.0f %%)  switches %lu\n",
      relayOn ? "ON" : "OFF", MODE_NAME[mode], rhOn, rhOff, (unsigned long)relaySwitches);
  say("Log           %lu rows (today: %lu), cloud queue %u bytes\n\n", (unsigned long)recordsTotal, (unsigned long)rowsToday,
      (unsigned)cloudPending());
}

void handleSerialCommand(String cmd) {
  cmd.trim(); if (!cmd.length()) return;
  String up = cmd; up.toUpperCase();
  if (up.startsWith("T ")) {
    int Y, M, D, h, m, s = 0;
    if (sscanf(cmd.c_str() + 2, "%d-%d-%d %d:%d:%d", &Y, &M, &D, &h, &m, &s) >= 5) {
      struct tm t = {}; t.tm_year = Y - 1900; t.tm_mon = M - 1; t.tm_mday = D; t.tm_hour = h; t.tm_min = m; t.tm_sec = s;
      setClockMs((int64_t)mktime(&t) * 1000, "serial"); lastPhoneSync = millis(); clockConfirmed("Serial");
      say("Clock set: %s\n", prettyNow().c_str());
    }
  } else if (up == "S") printStatus();
  else if (up == "A" || up == "AUTO") setMode(MODE_AUTO);
  else if (up == "OFF") setMode(MODE_OFF);
  else if (up == "ON") setMode(MODE_ON);
  else if (up == "R") startRelayTest(3, 2000);
  else say("S status | A auto | OFF | ON | R relay test | T 2026-12-06 14:30:00   (everything else: phone app)\n");
}

void pollSerial() {
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == '\n' || ch == '\r') { if (serialLine.length()) handleSerialCommand(serialLine); serialLine = ""; }
    else if (serialLine.length() < 64) serialLine += ch;
  }
}

// ------------------------------ web -----------------------------------
const char PAGE[] PROGMEM = R"HTML(<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Smart Dehumidifier</title>
<style>body{margin:0;background:#0a0b0b;color:#f3f5f1;font-family:system-ui,Segoe UI,Roboto,sans-serif}
.w{max-width:520px;margin:auto;padding:22px}.c{background:#141716;border:1px solid #242927;border-radius:22px;padding:20px;margin:14px 0}
.big{font-size:72px;font-weight:300;letter-spacing:-3px;line-height:1}.d{color:#8a908c;font-size:13px}
.pill{display:inline-block;background:#c8f23a;color:#000;border-radius:8px;padding:4px 10px;font-weight:700;font-size:12px}
a.b{display:block;text-align:center;padding:14px;border-radius:14px;text-decoration:none;font-weight:600;margin-top:10px;font-size:15px;border:1px solid #242927;background:#1c201e;color:#f3f5f1}
.p{background:#c8f23a!important;color:#000!important}.g{display:grid;grid-template-columns:1fr 1fr;gap:10px}</style></head><body><div class="w">
<div class="d">Smart Dehumidifier</div><h2 style="margin:4px 0 0">Classroom controller</h2>
<div class="c"><div class="d">Relative humidity (ESP 1)</div><div class="big"><span id="rh">--</span><span style="font-size:28px;color:#8a908c"> %</span></div>
<p><span class="pill" id="z">...</span> &nbsp; <span id="t">--</span> &deg;C</p><div class="d" id="info"></div></div>
<div class="c g"><div><div class="d">Dehumidifier</div><b id="rl">-</b></div><div><div class="d">Mode</div><b id="md">-</b></div>
<div><div class="d">ESP 1 link</div><b id="lk">-</b></div><div><div class="d">Storage</div><b id="sd">-</b></div>
<div><div class="d">Time (RTC)</div><b id="tm">-</b></div><div><div class="d">Rows saved</div><b id="ll">-</b></div></div>
<a class="b p" href="/app">Get the phone app</a><a class="b" href="/log.csv">Download log (CSV)</a>
<p class="d">Controls are in the phone app (admin password).</p>
</div><script>
function sync(){fetch('/api/time?epoch_ms='+Date.now()+'&src=browser')}sync();setInterval(sync,60000);
async function u(){try{const j=await (await fetch('/api/now')).json();
rh.textContent=j.rh==null?'--':j.rh.toFixed(1);t.textContent=j.temp==null?'--':j.temp.toFixed(1);
z.textContent=j.rh==null?'No data':j.rh<40?'Dry':j.rh<=60?'Within 40-60%':'Humid';
rl.textContent=j.relay?'ON':'OFF';md.textContent=j.mode;lk.textContent=j.link_ok?('OK '+j.esp1_rssi+' dBm'):'LOST';
sd.textContent=j.sd?'SD card':'Flash only';tm.textContent=j.time||'not set';ll.textContent=j.records;
info.textContent='Up '+Math.round(j.uptime_s/60)+' min - '+j.fw}catch(e){}}u();setInterval(u,5000)</script></body></html>)HTML";

void cors() { server.sendHeader("Access-Control-Allow-Origin", "*"); }
String num(float v, int d = 1) { return isnan(v) ? String("null") : String(v, d); }
String jstr(const String& s) { String o = s; o.replace("\\", "\\\\"); o.replace("\"", "\\\""); return "\"" + o + "\""; }
void sendJson(const String& s, int code = 200) { cors(); server.send(code, "application/json", s); }

bool isAdmin() {
  String k = server.hasHeader("X-Admin-Key") && server.header("X-Admin-Key").length() ? server.header("X-Admin-Key") : server.arg("key");
  return k.length() && k == adminPass;
}
bool needAdmin() {
  if (isAdmin()) return true;
  sendJson("{\"ok\":false,\"error\":\"admin password required\"}", 401);
  return false;
}

size_t cloudPending() {
  if (!fsOk || !LittleFS.exists(CLOUDQ)) return 0;
  File q = LittleFS.open(CLOUDQ, FILE_READ); size_t s = q.size(); q.close();
  return s > cloudOffset ? s - cloudOffset : 0;
}

void handleNow() {
  bool fresh = linkOk && sensorOk;
  String s = "{";
  s += "\"ok\":" + String(fresh ? "true" : "false");
  s += ",\"rh\":" + (fresh ? num(liveRh) : String("null")) + ",\"temp\":" + (fresh ? num(liveT) : String("null"));
  s += ",\"rh_raw\":" + num(rawRh) + ",\"temp_raw\":" + num(rawT);
  s += ",\"age_s\":" + String(liveMs ? (millis() - liveMs) / 1000 : 0);
  s += ",\"relay\":" + String(relayOn ? 1 : 0);
  s += ",\"relay_out\":" + String((testing ? testOut : relayOn) ? 1 : 0);
  s += ",\"test\":" + String(testing ? "true" : "false") + ",\"test_steps\":" + String(testSteps);
  s += ",\"switches\":" + String(relaySwitches) + ",\"min_switch_s\":" + String(MIN_SWITCH_S);
  s += ",\"mode\":\"" + String(MODE_NAME[mode]) + "\",\"rh_on\":" + String(rhOn, 0) + ",\"rh_off\":" + String(rhOff, 0);
  s += ",\"link_ok\":" + String(linkOk ? "true" : "false") + ",\"esp1_rssi\":" + String(esp1Rssi);
  s += ",\"esp1_mac\":\"" + (esp1Known ? macStr(esp1Mac) : String("")) + "\",\"esp1_packets\":" + String(esp1Packets);
  s += ",\"esp1_lost\":0,\"esp1_backfilled\":" + String(esp1Backfilled) + ",\"esp1_buffered\":" + String(esp1Buffered);
  s += ",\"esp1_boots\":" + String(esp1Boots) + ",\"esp1_uptime_s\":" + String(esp1Uptime);
  s += ",\"esp1_channel\":" + String(esp1Channel) + ",\"esp1_fw\":\"" + esp1Fw + "\"";
  s += ",\"esp1_last_s\":" + String(lastPacketMs ? (millis() - lastPacketMs) / 1000 : -1);
  s += ",\"reads_ok\":" + String(esp1ReadsOk) + ",\"reads_fail\":" + String(esp1ReadsFail);
  s += ",\"records\":" + String(recordsTotal) + ",\"rows_today\":" + String(rowsToday) + ",\"interval_s\":60";
  s += ",\"uptime_s\":" + String(millis() / 1000) + ",\"reset_reason\":\"" + resetReason + "\"";
  s += ",\"time\":\"" + stamp() + "\",\"time_source\":\"" + timeSource + "\"";
  s += ",\"clock_trusted\":" + String(clockTrusted ? "true" : "false") + ",\"held_rows\":" + String(heldRowN);
  s += ",\"rtc\":" + String(rtcOk ? "true" : "false") + ",\"oled\":" + String(oledOk ? "true" : "false");
  s += ",\"sd\":" + String(sdOk ? "true" : "false");
  if (sdOk) {   // usedBytes() scans the FAT: refresh at most every 5 min
    static uint32_t sdAt = 0, sdTot = 0, sdUsed = 0;
    if (!sdAt || millis() - sdAt > 300000UL) { sdAt = millis(); sdTot = SD.totalBytes() / 1048576ULL; sdUsed = SD.usedBytes() / 1048576ULL; }
    s += ",\"sd_total_mb\":" + String(sdTot) + ",\"sd_used_mb\":" + String(sdUsed) + ",\"sd_card_mb\":" + String((uint32_t)(SD.cardSize() / 1048576ULL));
  }
  s += ",\"flash_used_kb\":" + String(fsOk ? LittleFS.usedBytes() / 1024 : 0) + ",\"flash_total_kb\":" + String(fsOk ? LittleFS.totalBytes() / 1024 : 0);
  s += ",\"i2c\":" + jstr(i2cFound);
  s += ",\"clients\":" + String(WiFi.softAPgetStationNum());
  s += ",\"log_lines\":" + String(recordsTotal) + ",\"log_every_min\":1,\"log_full\":false";
  s += ",\"cloud_channel\":" + jstr(tsChannel) + ",\"cloud_pending_bytes\":" + String(cloudPending());
  s += ",\"cloud_last_upload\":" + String(cloudLastUpload) + ",\"cloud_last_rows\":" + String(cloudLastRows);
  s += ",\"default_pass\":" + String(adminPass == DEF_ADMIN_PASS ? "true" : "false");
  s += ",\"apk\":" + String(sdOk && SD.exists("/app.apk") ? "true" : "false");
  s += ",\"fw\":\"" + String(FW) + "\"}";
  sendJson(s);
}

// [age_s, rh, temp, relay] for each saved minute of the last 24 h, oldest first.
void handleHistory() {
  cors();
  server.setContentLength(CONTENT_LENGTH_UNKNOWN);
  server.send(200, "application/json", "");
  server.sendContent("{\"interval_s\":60,\"items\":[");
  String chunk; bool first = true;
  if (timeValid()) {
    time_t now = time(nullptr); uint32_t nm = now / 60;
    for (uint32_t m = nm - (NS - 1); m <= nm; m++) {
      const Slot& r = slots[m % NS];
      if (r.m != m) continue;
      if (!first) chunk += ','; first = false;
      chunk += "[" + String((long)(now - (time_t)m * 60)) + "," + String(r.rh, 1) + "," + String(r.t, 1) + "," + String(r.relay) + "]";
      if (chunk.length() > 1200) { server.sendContent(chunk); chunk = ""; }
    }
  }
  chunk += "]}"; server.sendContent(chunk); server.sendContent("");
}

void handleTime() {
  int64_t ms = 0;
  if (server.hasArg("epoch_ms")) ms = atoll(server.arg("epoch_ms").c_str());
  else if (server.hasArg("epoch")) ms = atoll(server.arg("epoch").c_str()) * 1000LL;
  if (ms < 1700000000000LL) { sendJson("{\"ok\":false}", 400); return; }
  bool had = timeValid();
  int64_t drift = had ? ms - nowMs() : 0;
  bool applied = false, force = server.hasArg("force");
  lastPhoneSync = millis();
  if (!had || llabs(drift) >= 500 || force || !clockTrusted) {
    String src = server.hasArg("src") ? server.arg("src") : "phone";
    setClockMs(ms, src); applied = true;
    say("Clock %s from %s: %s (was off by %+.1f s)\n", had ? "corrected" : "set", src.c_str(), prettyNow().c_str(), drift / 1000.0);
  }
  clockConfirmed("the app");
  sendJson("{\"ok\":true,\"applied\":" + String(applied ? "true" : "false") + ",\"drift_ms\":" + String((long)drift) +
           ",\"time\":\"" + stamp() + "\"}");
}

void handleAuth() {
  bool ok = isAdmin();
  if (!ok) say("Admin login failed (wrong password)\n");
  sendJson(String("{\"ok\":") + (ok ? "true" : "false") + ",\"default_pass\":" + (adminPass == DEF_ADMIN_PASS ? "true" : "false") + "}", ok ? 200 : 401);
}

void handleConfig() {
  bool admin = isAdmin();
  String s = "{\"rh_on\":" + String(rhOn, 0) + ",\"rh_off\":" + String(rhOff, 0) + ",\"ts_channel\":" + jstr(tsChannel) +
             ",\"ts_read\":" + jstr(tsRead) + ",\"has_write\":" + (tsWrite.length() ? "true" : "false");
  s += ",\"cal_rh_gain\":" + String(calRhGain, 3) + ",\"cal_rh_off\":" + String(calRhOff, 2) + ",\"cal_t_off\":" + String(calTOff, 2);
  if (admin) s += ",\"ts_write\":" + jstr(tsWrite);
  s += ",\"admin\":" + String(admin ? "true" : "false") + "}";
  sendJson(s);
}

// /api/config/set?key=..&rh_on=60&rh_off=55&pass=new&ts_channel=..&ts_write=..&ts_read=..
void handleConfigSet() {
  if (!needAdmin()) return;
  String changed;
  if (server.hasArg("rh_on") || server.hasArg("rh_off")) {
    float on = server.hasArg("rh_on") ? server.arg("rh_on").toFloat() : rhOn;
    float off = server.hasArg("rh_off") ? server.arg("rh_off").toFloat() : rhOff;
    if (on < 30 || on > 95 || off < 25 || off > 90 || on - off < 2) {
      sendJson("{\"ok\":false,\"error\":\"ON must be 30-95 %, OFF 25-90 %, and ON at least 2 % above OFF\"}", 400); return;
    }
    rhOn = on; rhOff = off; prefs.putFloat("rhOn", on); prefs.putFloat("rhOff", off);
    changed += "thresholds ON " + String(on, 0) + " OFF " + String(off, 0) + "; ";
    control();
  }
  if (server.hasArg("cal_rh_gain") || server.hasArg("cal_rh_off") || server.hasArg("cal_t_off")) {
    float a = server.hasArg("cal_rh_gain") ? server.arg("cal_rh_gain").toFloat() : calRhGain;
    float b = server.hasArg("cal_rh_off") ? server.arg("cal_rh_off").toFloat() : calRhOff;
    float t = server.hasArg("cal_t_off") ? server.arg("cal_t_off").toFloat() : calTOff;
    if (a < 0.7f || a > 1.3f || b < -25 || b > 25 || t < -5 || t > 5) {
      sendJson("{\"ok\":false,\"error\":\"gain must be 0.7-1.3, RH offset -25..25 %, temperature offset -5..5 C\"}", 400); return;
    }
    String d = "RH = " + String(calRhGain, 3) + " x raw " + (calRhOff < 0 ? "- " : "+ ") + String(fabsf(calRhOff), 2) +
               ", T offset " + String(calTOff, 2) + "  ->  RH = " + String(a, 3) + " x raw " + (b < 0 ? "- " : "+ ") +
               String(fabsf(b), 2) + ", T offset " + String(t, 2);
    calRhGain = a; calRhOff = b; calTOff = t;
    prefs.putFloat("calA", a); prefs.putFloat("calB", b); prefs.putFloat("calT", t);
    logEvent("CALIBRATION", d);
  }
  if (server.hasArg("pass")) {
    String p = server.arg("pass");
    if (p.length() < 4 || p.length() > 32) { sendJson("{\"ok\":false,\"error\":\"password must be 4-32 characters\"}", 400); return; }
    adminPass = p; prefs.putString("pass", p); changed += "admin password; ";
  }
  if (server.hasArg("ts_channel")) { tsChannel = server.arg("ts_channel"); tsChannel.trim(); prefs.putString("tsCh", tsChannel); changed += "cloud channel; "; }
  if (server.hasArg("ts_write"))   { tsWrite = server.arg("ts_write"); tsWrite.trim(); prefs.putString("tsW", tsWrite); changed += "cloud write key; "; }
  if (server.hasArg("ts_read"))    { tsRead = server.arg("ts_read"); tsRead.trim(); prefs.putString("tsR", tsRead); changed += "cloud read key; "; }
  if (changed.length()) logEvent("SETTINGS", changed);
  handleConfig();
}

void handleMode() {
  if (!needAdmin()) return;
  String v = server.arg("set"); v.toLowerCase();
  if (v == "auto") setMode(MODE_AUTO); else if (v == "off") setMode(MODE_OFF); else if (v == "on") setMode(MODE_ON);
  sendJson("{\"ok\":true,\"mode\":\"" + String(MODE_NAME[mode]) + "\",\"relay\":" + String(relayOn ? 1 : 0) + "}");
}

void handleRelayTest() {
  if (!needAdmin()) return;
  if (server.hasArg("stop")) stopRelayTest("stopped from app");
  else startRelayTest(server.hasArg("cycles") ? server.arg("cycles").toInt() : 3,
                      server.hasArg("interval_ms") ? server.arg("interval_ms").toInt() : 1000);
  sendJson("{\"ok\":true,\"test\":" + String(testing ? "true" : "false") + ",\"test_steps\":" + String(testSteps) + "}");
}

bool rebootPending = false; uint32_t rebootAt = 0;
void handleReboot() {
  if (!needAdmin()) return;
  logEvent("RESTART", "ESP 2 restarted from the app");
  sendJson("{\"ok\":true}");
  rebootPending = true; rebootAt = millis() + 800;
}

// /api/esp1?cmd=repair|restart|rescan  -> sent to ESP 1 with the next ACK (within a minute)
void handleEsp1Cmd() {
  if (!needAdmin()) return;
  String c = server.arg("cmd");
  uint8_t v = c == "repair" ? CMD_REPAIR : c == "restart" ? CMD_RESTART : c == "rescan" ? CMD_RESCAN : CMD_NONE;
  if (v == CMD_NONE) { sendJson("{\"ok\":false,\"error\":\"cmd must be repair, restart or rescan\"}", 400); return; }
  pendingCmd = v;
  logEvent("ESP1_COMMAND", c + " (sent with the next reading)");
  sendJson("{\"ok\":true}");
}

void handleSdRetry() {
  if (!needAdmin()) return;
  bool was = sdOk;
  trySd();
  if (sdOk && !was) { logEvent("SD_INSERTED"); moveFlashToSd(); }
  sendJson("{\"ok\":true,\"sd\":" + String(sdOk ? "true" : "false") + "}");
}

// Console: /api/console?since=N -> lines printed after N
void handleConsole() {
  uint32_t since = server.hasArg("since") ? strtoul(server.arg("since").c_str(), nullptr, 10) : 0;
  uint32_t first = conTotal > CON_N ? conTotal - CON_N : 0;
  if (since < first) since = first;
  cors();
  server.setContentLength(CONTENT_LENGTH_UNKNOWN);
  server.send(200, "application/json", "");
  String c = "{\"next\":" + String(conTotal) + ",\"lines\":[";
  for (uint32_t i = since; i < conTotal; i++) {
    if (i > since) c += ',';
    c += jstr(conBuf[i % CON_N]);
    if (c.length() > 1500) { server.sendContent(c); c = ""; }
  }
  c += "]}"; server.sendContent(c); server.sendContent("");
}

bool safePath(const String& p) {
  return (p == "/" || p.startsWith("/data") || p.startsWith("/events")) && p.indexOf("..") < 0;
}

fs::FS* pickFs(const String& want) {
  if (want == "flash") return fsOk ? (fs::FS*)&LittleFS : nullptr;
  return sdOk ? (fs::FS*)&SD : (fsOk ? (fs::FS*)&LittleFS : nullptr);
}

// /api/files?dir=/data/2026-12[&fs=sd|flash]
void handleFiles() {
  String dir = server.hasArg("dir") ? server.arg("dir") : "/";
  if (!safePath(dir)) { sendJson("{\"ok\":false,\"error\":\"bad path\"}", 400); return; }
  fs::FS* fs = pickFs(server.arg("fs"));
  if (!fs) { sendJson("{\"ok\":false,\"error\":\"no storage\"}", 503); return; }
  String s = "{\"ok\":true,\"fs\":\"" + String(fs == (fs::FS*)&SD ? "sd" : "flash") + "\",\"dir\":" + jstr(dir) + ",\"items\":[";
  bool first = true;
  if (dir == "/") {
    for (const char* d : { "data", "events" }) {
      if (!fs->exists(String("/") + d)) continue;
      s += String(first ? "" : ",") + "{\"name\":\"" + d + "\",\"dir\":true,\"size\":0}"; first = false;
    }
  } else {
    File d = fs->open(dir);
    if (d && d.isDirectory()) {
      File e = d.openNextFile();
      while (e) {
        String n = String(e.name()); n = n.substring(n.lastIndexOf('/') + 1);
        s += String(first ? "" : ",") + "{\"name\":" + jstr(n) + ",\"dir\":" + (e.isDirectory() ? "true" : "false") +
             ",\"size\":" + String((uint32_t)e.size()) + "}";
        first = false; e.close(); e = d.openNextFile();
      }
      d.close();
    }
  }
  s += "]}";
  sendJson(s);
}

void handleFile() {
  String p = server.arg("path");
  if (!safePath(p) || p == "/") { sendJson("{\"ok\":false,\"error\":\"bad path\"}", 400); return; }
  fs::FS* fs = pickFs(server.arg("fs"));
  if (!fs || !fs->exists(p)) { sendJson("{\"ok\":false,\"error\":\"not found\"}", 404); return; }
  File f = fs->open(p, FILE_READ);
  cors();
  server.sendHeader("Content-Disposition", "attachment; filename=\"" + p.substring(p.lastIndexOf('/') + 1) + "\"");
  server.streamFile(f, "text/csv");
  f.close();
}

// /api/file/delete?path=/data/2026-12/2026-12-06.csv[&fs=sd|flash]&key=..  (admin)
// Deletes one day file or one month folder. Every deletion is recorded as a FILE_DELETED event.
// The all-days files /log.csv and /events.csv are not changed.
void handleFileDelete() {
  if (!needAdmin()) return;
  String p = server.arg("path");
  if (!safePath(p) || p == "/" || p == "/data" || p == "/events" || p.endsWith("/")) {
    sendJson("{\"ok\":false,\"error\":\"only a day file or a month folder can be deleted\"}", 400); return;
  }
  fs::FS* fs = pickFs(server.arg("fs"));
  if (!fs || !fs->exists(p)) { sendJson("{\"ok\":false,\"error\":\"not found\"}", 404); return; }
  File f = fs->open(p);
  bool dir = f && f.isDirectory();
  uint32_t size = f && !dir ? f.size() : 0;
  if (f) f.close();
  if (dir) rmTree(*fs, p); else fs->remove(p);
  bool gone = !fs->exists(p);
  if (gone) logEvent("FILE_DELETED", p + (dir ? " (folder)" : " (" + String(size) + " bytes)") +
                                     (fs == (fs::FS*)&SD ? " on SD" : " in flash") + " - deleted from the app");
  sendJson(String("{\"ok\":") + (gone ? "true" : "false") + (gone ? "}" : ",\"error\":\"could not delete\"}"), gone ? 200 : 500);
}

// Cloud queue for the phone: /api/rows?limit=300 -> rows from the queue, "next" = offset to ACK after upload
void handleRows() {
  int limit = constrain(server.hasArg("limit") ? server.arg("limit").toInt() : 300, 1, 900);
  String s = "{\"ok\":true,\"offset\":" + String(cloudOffset) + ",\"rows\":[";
  uint32_t next = cloudOffset; int n = 0;
  if (fsOk && LittleFS.exists(CLOUDQ)) {
    File q = LittleFS.open(CLOUDQ, FILE_READ);
    if (cloudOffset > q.size()) cloudOffset = next = 0;
    q.seek(cloudOffset);
    char buf[120];
    while (q.available() && n < limit) {
      size_t len = q.readBytesUntil('\n', buf, sizeof buf - 1); buf[len] = 0;
      next = q.position();
      if (len < 5) continue;
      s += String(n ? "," : "") + "[" + buf + "]"; n++;
    }
    q.close();
  }
  s += "],\"next\":" + String(next) + ",\"pending_bytes\":" + String(cloudPending()) + "}";
  sendJson(s);
}

// /api/cloud/ack?next=N&rows=R  (after the phone uploaded the rows)
void handleCloudAck() {
  if (!needAdmin()) return;
  uint32_t next = strtoul(server.arg("next").c_str(), nullptr, 10);
  File q = LittleFS.open(CLOUDQ, FILE_READ); size_t size = q ? q.size() : 0; if (q) q.close();
  if (next > size) next = size;
  cloudOffset = next;
  cloudLastUpload = timeValid() ? time(nullptr) : 0;
  cloudLastRows = server.arg("rows").toInt();
  if (cloudOffset >= size) { LittleFS.remove(CLOUDQ); cloudOffset = 0; cloudFullWarned = false; }
  prefs.putUInt("cOff", cloudOffset); prefs.putUInt("cLast", cloudLastUpload); prefs.putUInt("cRows", cloudLastRows);
  say("Cloud: phone uploaded %lu rows to ThingSpeak\n", (unsigned long)cloudLastRows);
  sendJson("{\"ok\":true,\"pending_bytes\":" + String(cloudPending()) + "}");
}

void streamCsv(const char* path, const char* header, const char* name) {
  cors();
  fs::FS* fs = sdOk && SD.exists(path) ? (fs::FS*)&SD : nullptr;
  String today = dayPath(!strcmp(path, "/log.csv") ? "/data" : "/events", time(nullptr));
  if (!fs && fsOk && LittleFS.exists(today)) { File f = LittleFS.open(today, FILE_READ); server.streamFile(f, "text/csv"); f.close(); return; }
  if (!fs) { server.send(200, "text/csv", String(header) + "\n"); return; }
  File f = fs->open(path, FILE_READ);
  server.sendHeader("Content-Disposition", String("attachment; filename=\"") + name + "\"");
  server.streamFile(f, "text/csv");
  f.close();
}

void handleClear() {
  if (!needAdmin()) return;
  if (server.arg("confirm") != "yes") { sendJson("{\"ok\":false,\"error\":\"confirm=yes required\"}", 400); return; }
  for (const char* p : { "/data", "/events" }) { if (fsOk) rmTree(LittleFS, p); if (sdOk) rmTree(SD, p); }
  for (const char* p : { "/log.csv", "/events.csv" }) { if (fsOk) LittleFS.remove(p); if (sdOk) SD.remove(p); }
  if (fsOk) LittleFS.remove(CLOUDQ);
  cloudOffset = 0; prefs.putUInt("cOff", 0);
  for (auto& s : slots) s.m = 0;
  recordsTotal = 0; rowsToday = 0;
  logEvent("LOGS_CLEARED", "from the app");
  sendJson("{\"ok\":true}");
}

// ---- App download (APK on the SD card as /app.apk) ----
const char* APK_PATH = "/app.apk";
File apkUp; uint32_t apkUpBytes = 0; bool apkUpAllowed = false;
bool apkReady() { return sdOk && SD.exists(APK_PATH); }
float apkMb() { if (!apkReady()) return 0; File f = SD.open(APK_PATH); float mb = f.size() / 1048576.0f; f.close(); return mb; }

const char APP_HEAD[] PROGMEM = R"HTML(<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Smart Dehumidifier app</title>
<style>body{margin:0;background:#0a0b0b;color:#f3f5f1;font-family:system-ui,Segoe UI,Roboto,sans-serif}
.w{max-width:520px;margin:auto;padding:22px}.c{background:#141716;border:1px solid #242927;border-radius:22px;padding:20px;margin:14px 0}
.d{color:#8a908c;font-size:14px;line-height:1.5}a.b,button{display:block;width:100%;box-sizing:border-box;text-align:center;padding:16px;border-radius:14px;text-decoration:none;font-weight:700;font-size:16px;border:0;background:#c8f23a;color:#000}
ol{padding-left:20px;line-height:1.7}input{margin:12px 0;color:#f3f5f1;width:100%;padding:10px;box-sizing:border-box;background:#1c201e;border:1px solid #242927;border-radius:10px}</style></head><body><div class="w">
<div class="d">Smart Dehumidifier</div><h2 style="margin:4px 0 0">Get the app</h2>)HTML";

void handleAppPage() {
  String s = FPSTR(APP_HEAD);
  if (apkReady()) {
    s += "<div class='c'><a class='b' href='/app.apk'>Download app (" + String(apkMb(), 1) + " MB)</a>"
         "<ol class='d'><li>Wait for the download to finish (about 1 minute).</li>"
         "<li>Open <b>SmartDehumidifier.apk</b> from the notification or Downloads.</li>"
         "<li>If Android asks, allow <b>Install unknown apps</b> for your browser, then tap Install.</li>"
         "<li>Open the app &rarr; it connects to this hotspot by itself.</li></ol></div>";
  } else {
    s += "<div class='c'><b>The app file is not on the SD card yet.</b><p class='d'>"
         + String(sdOk ? "Copy it to the card as app.apk, or upload it at <a style='color:#c8f23a' href='/app/upload'>/app/upload</a>."
                       : "Insert the SD card first (FAT32).") + "</p></div>";
  }
  s += "</div></body></html>";
  server.send(200, "text/html", s);
}

void handleApk() {
  if (!apkReady()) { server.sendHeader("Location", "/app"); server.send(303); return; }
  File f = SD.open(APK_PATH, FILE_READ);
  server.sendHeader("Content-Disposition", "attachment; filename=\"SmartDehumidifier.apk\"");
  say("App download started by a phone (%.1f MB)\n", f.size() / 1048576.0f);
  server.streamFile(f, "application/vnd.android.package-archive");
  f.close();
}

void handleApkUploadPage() {
  String s = FPSTR(APP_HEAD);
  s += "<div class='c'><form id='f' method='POST' enctype='multipart/form-data'>"
       "<div class='d'>Admin password</div><input type='password' id='k'>"
       "<div class='d'>App file (.apk) - saved on the SD card as app.apk</div><input type='file' name='apk' accept='.apk'>"
       "<button onclick=\"f.action='/app/upload?key='+encodeURIComponent(k.value)\">Upload</button></form>"
       "<p class='d'>Now on card: " + String(apkReady() ? String(apkMb(), 1) + " MB" : String("nothing")) + "</p></div></div></body></html>";
  server.send(200, "text/html", s);
}

void handleApkUploadData() {
  HTTPUpload& up = server.upload();
  if (up.status == UPLOAD_FILE_START) {
    apkUpBytes = 0; apkUpAllowed = isAdmin();
    if (apkUpAllowed && sdOk) { SD.remove("/app.tmp"); apkUp = SD.open("/app.tmp", FILE_WRITE); }
  } else if (up.status == UPLOAD_FILE_WRITE) {
    if (apkUp) { apkUp.write(up.buf, up.currentSize); apkUpBytes += up.currentSize; }
    esp_task_wdt_reset();
  } else if (up.status == UPLOAD_FILE_END) {
    if (apkUp) { apkUp.close(); SD.remove(APK_PATH); SD.rename("/app.tmp", APK_PATH); logEvent("APP_UPLOADED", String(apkUpBytes / 1048576.0f, 1) + " MB"); }
  } else if (up.status == UPLOAD_FILE_ABORTED) {
    if (apkUp) apkUp.close();
    SD.remove("/app.tmp");
  }
}

// ------------------------------ main ----------------------------------
const char* resetName(esp_reset_reason_t r) {
  switch (r) {
    case ESP_RST_POWERON: return "power on";
    case ESP_RST_BROWNOUT: return "BROWNOUT (power dip)";
    case ESP_RST_PANIC: return "crash (panic)";
    case ESP_RST_TASK_WDT: case ESP_RST_INT_WDT: case ESP_RST_WDT: return "watchdog (froze)";
    case ESP_RST_SW: return "restart (software/app)";
    case ESP_RST_EXT: return "reset button";
    default: return "other";
  }
}

void setup() {
  relayWrite(false);
  pinMode(RELAY_PIN, OUTPUT);
  relayWrite(false);
  Serial.begin(115200);
  delay(300);
  setenv("TZ", TZ_PH, 1); tzset();
  resetReason = resetName(esp_reset_reason());
  say("\n\n===== Smart Dehumidifier - ESP 2 Main controller (%s) =====\n", FW);
  say("Last reset: %s\n", resetReason.c_str());

  esp_task_wdt_config_t wdt = { .timeout_ms = 120000, .idle_core_mask = 0, .trigger_panic = true };
  esp_task_wdt_reconfigure(&wdt);
  esp_task_wdt_add(NULL);

  prefs.begin("esp2", false);
  mode = (Mode)prefs.getUChar("mode", MODE_AUTO); if (mode > MODE_ON) mode = MODE_AUTO;
  rhOn = prefs.getFloat("rhOn", DEF_RH_ON); rhOff = prefs.getFloat("rhOff", DEF_RH_OFF);
  if (rhOn - rhOff < 2) { rhOn = DEF_RH_ON; rhOff = DEF_RH_OFF; }
  bool calDefault = !prefs.isKey("calB");      // never set from the app: use (and record) the video-test default
  calRhGain = prefs.getFloat("calA", DEF_CAL_RH_GAIN); calRhOff = prefs.getFloat("calB", DEF_CAL_RH_OFF);
  calTOff = prefs.getFloat("calT", DEF_CAL_T_OFF);
  if (calDefault) {
    prefs.putFloat("calA", calRhGain); prefs.putFloat("calB", calRhOff); prefs.putFloat("calT", calTOff);
    pendingCalEvent = true;                     // logged once the event log is ready (below)
  }
  lastSavedT = lastSavedPersisted = prefs.getUInt("lastT", 0);  adminPass = prefs.getString("pass", DEF_ADMIN_PASS);
  tsChannel = prefs.getString("tsCh", ""); tsWrite = prefs.getString("tsW", ""); tsRead = prefs.getString("tsR", "");
  cloudOffset = prefs.getUInt("cOff", 0); cloudLastUpload = prefs.getUInt("cLast", 0); cloudLastRows = prefs.getUInt("cRows", 0);
  if (prefs.getBytesLength("esp1") == 6) { prefs.getBytes("esp1", esp1Mac, 6); esp1Known = true; }

  Wire.begin(I2C_SDA, I2C_SCL);
  Wire.setTimeOut(50);
  esp_log_level_set("i2c.master", ESP_LOG_NONE);
  i2cScan();
  rtcOk = i2cPresent(0x68);
  say("RTC DS3231: %s\n", rtcOk ? "found" : "NOT FOUND - check SDA 21, SCL 22, VCC 3V3, GND");
  rtcSync(true);
  oledOk = i2cPresent(0x3C);
  if (oledOk) { oled.setI2CAddress(0x3C << 1); oled.setBusClock(400000); oled.begin(); }
  say("OLED: %s\n", oledOk ? "found" : "not connected");
  oledSplash();

  fsOk = LittleFS.begin(true);
  trySd();
  if (!sdOk) say("SD card: none - saving to internal flash (insert a FAT32 card any time)\n");
  else moveFlashToSd();
  reloadHistory();

  WiFi.persistent(false);                     // never reuse Wi-Fi settings saved by older firmware
  WiFi.mode(WIFI_OFF);
  delay(100);
  WiFi.mode(WIFI_AP);
  esp_wifi_set_protocol(WIFI_IF_AP, WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G | WIFI_PROTOCOL_11N
#if LONG_RANGE
                                     | WIFI_PROTOCOL_LR
#endif
  );
  bool apOk = false;
  for (int i = 0; i < 3 && !apOk; i++) {
    apOk = WiFi.softAP(AP_SSID, AP_PASS, AP_CHANNEL, 0, 4);
    if (!apOk) { say("Hotspot start failed, retrying...\n"); delay(500); }
  }
  esp_wifi_set_ps(WIFI_PS_NONE);
  esp_wifi_set_max_tx_power(78);              // 19.5 dBm, the maximum
  {
    uint8_t proto = 0; esp_wifi_get_protocol(WIFI_IF_AP, &proto);
    uint8_t ch = 0; wifi_second_chan_t sc; esp_wifi_get_channel(&ch, &sc);
    int8_t pw = 0; esp_wifi_get_max_tx_power(&pw);
    wifi_config_t cf = {}; esp_wifi_get_config(WIFI_IF_AP, &cf);
    say("Hotspot: %s  \"%s\" hidden=%d  ch %d  proto 0x%02X  tx %.1f dBm  MAC %s\n", apOk ? "started" : "FAILED",
        (const char*)cf.ap.ssid, cf.ap.ssid_hidden, ch, proto, pw / 4.0, WiFi.softAPmacAddress().c_str());
  }
  if (esp_now_init() != ESP_OK) { say("ESP-NOW init FAILED - restarting\n"); delay(2000); ESP.restart(); }
  esp_now_register_recv_cb(onRecv);
  if (esp1Known) ensurePeer(esp1Mac);

  const char* hk[] = { "X-Admin-Key" };
  server.collectHeaders(hk, 1);
  server.on("/", [] { server.send_P(200, "text/html", PAGE); });
  server.on("/api/now", handleNow);
  server.on("/api/history", handleHistory);
  server.on("/api/time", handleTime);
  server.on("/api/auth", handleAuth);
  server.on("/api/config", handleConfig);
  server.on("/api/config/set", handleConfigSet);
  server.on("/api/mode", handleMode);
  server.on("/api/relay/test", handleRelayTest);
  server.on("/api/reboot", handleReboot);
  server.on("/api/esp1", handleEsp1Cmd);
  server.on("/api/sd/retry", handleSdRetry);
  server.on("/api/console", handleConsole);
  server.on("/api/files", handleFiles);
  server.on("/file", handleFile);
  server.on("/api/file/delete", handleFileDelete);
  server.on("/api/rows", handleRows);
  server.on("/api/cloud/ack", handleCloudAck);
  server.on("/log.csv", [] { streamCsv("/log.csv", LOG_HEADER, "classroom_log.csv"); });
  server.on("/events.csv", [] { streamCsv("/events.csv", EVT_HEADER, "classroom_events.csv"); });
  server.on("/log/clear", handleClear);
  server.on("/app", handleAppPage);
  server.on("/app.apk", handleApk);
  server.on("/app/upload", HTTP_GET, handleApkUploadPage);
  server.on("/app/upload", HTTP_POST, [] {
    server.send(200, "text/html", String("<meta name='viewport' content='width=device-width'><body style='font-family:sans-serif;background:#0a0b0b;color:#f3f5f1;padding:24px'>")
                + (!apkUpAllowed ? String("Wrong admin password.") : apkReady() ? "Saved: app.apk, " + String(apkMb(), 1) + " MB. <a style='color:#c8f23a' href='/app'>Open download page</a>"
                                                    : String("Upload failed - is the SD card inserted?")) + "</body>");
  }, handleApkUploadData);
  server.onNotFound([] { sendJson("{\"ok\":false,\"error\":\"not found\"}", 404); });
  server.begin();

  printStatus();
  logEvent("BOOT", String(FW) + "; reset: " + resetReason + "; mode " + MODE_NAME[mode]);
  if (pendingCalEvent)
    logEvent("CALIBRATION", "firmware default from the side-by-side video test of 10 Dec 2026: RH = " + String(calRhGain, 3) +
                            " x raw " + (calRhOff < 0 ? "- " : "+ ") + String(fabsf(calRhOff), 2) + ", T offset " + String(calTOff, 2));
  say("Waiting for ESP 1 readings (one per minute)...\n");
}

void loop() {
  esp_task_wdt_reset();
  server.handleClient();
  pollSerial();
  while (qTail != qHead) {
    int i = qTail;
    handlePacket(qMsg[i], qMac[i], qRssi[i]);
    qTail = (qTail + 1) % QN;
  }
  runRelayTest();
  tickMinute();
  uint32_t now = millis();
  static uint32_t lastCtl = 0;
  if (now - lastCtl >= 1000) { lastCtl = now; control(); }
  if (now - lastRtcSync >= 600000UL) { lastRtcSync = now; rtcSync(false); }
  if (!sdOk && now - lastSdTry >= 30000UL) { trySd(); if (sdOk) { logEvent("SD_INSERTED"); moveFlashToSd(); } }
  if (now - lastOled >= 70) { lastOled = now; drawOled(); }
  if (rebootPending && (int32_t)(now - rebootAt) >= 0) ESP.restart();
  delay(2);
}
