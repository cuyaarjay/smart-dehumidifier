/*
  Smart Dehumidifier — Pre-prototype ROOM LOGGER (ESP32 + DHT22 only)
  Thesis: MS Electronics Engineering, Bulacan State University (M. Factor)

  Open in Arduino IDE, upload, then Tools > Serial Monitor at 115200 baud.
  Every 5 s the Serial Monitor prints one line:

    Date        Day  Time (PHT)   RH %   dRH    Temp C  dT     Zone
    2026-12-06  Sun  00:31:05     75.2   +0.1   30.1    0.0    HUMID >60%

  Clock (Philippine time, UTC+8)
    The ESP32 has no RTC and its hotspot has no internet, so the time comes from
    your phone: open the Smart Dehumidifier app (or http://192.168.4.1) while
    connected to the hotspot. The app sends the phone's exact time (milliseconds)
    and re-checks it every minute. You can also type in the Serial Monitor:
        T 2026-12-06 00:30:00     set date & time (Philippine time)
    Other commands:  S = status   L = print the log   H = help   CLEAR = erase log
    Note: opening the Serial Monitor restarts most ESP32 boards, which clears
    the clock — just open the app again (it syncs within a few seconds).

  Hotspot: "SmartDehum-ESP32", password "dehumidify", address http://192.168.4.1

  Wiring (DHT22 3-pin module: + / OUT / -)
    +   -> ESP32 3V3
    OUT -> ESP32 GPIO4
    -   -> ESP32 GND

  Libraries: "DHT sensor library" + "Adafruit Unified Sensor" (Adafruit).
  Board: ESP32 Dev Module (Arduino core for ESP32 3.x).

  Data
    - Reads the DHT22 every 5 s and applies calibration offsets.
    - Keeps 24 h of 1-minute averages in RAM (app charts).
    - Appends an averaged record to /log.csv in flash every LOG_EVERY_MIN
      minutes (aligned to the clock once the time is set). Survives power loss.
    - Web: /  /api/now  /api/history  /api/time  /log.csv  /log/clear?confirm=yes
*/

#include <WiFi.h>
#include <WebServer.h>
#include <LittleFS.h>
#include <DHT.h>
#include <time.h>
#include <sys/time.h>

// ------------------------------ SETTINGS ------------------------------
#define DHT_PIN   4
#define DHT_TYPE  DHT22
#define LED_PIN   2                      // on-board LED on most ESP32 boards

const float    RH_OFFSET = 0.0f;         // from calibration: reference − sensor
const float    T_OFFSET  = 0.0f;
const uint32_t SAMPLE_MS = 5000;         // DHT22: no faster than every 2 s
const uint16_t LOG_EVERY_MIN = 5;        // flash log interval (use 30 to match Chapter III)
const bool     PRINT_EVERY_READING = true;  // false = print only the 1-minute averages

const char* AP_SSID = "SmartDehum-ESP32";
const char* AP_PASS = "dehumidify";      // at least 8 characters
const char* TZ_PH   = "PHT-8";           // Philippine time, UTC+8
const char* FW      = "room-logger-ap 1.1";
// ----------------------------------------------------------------------

DHT dht(DHT_PIN, DHT_TYPE);
WebServer server(80);

struct Rec { uint32_t ms; float rh; float t; };
const int HIST_N = 1440;                 // 24 h of 1-minute averages
Rec hist[HIST_N];
int histHead = 0, histCount = 0;
uint32_t recordsTotal = 0;

float liveRh = NAN, liveT = NAN, rawRh = NAN, rawT = NAN, prevRh = NAN, prevT = NAN;
uint32_t liveMs = 0, readsOk = 0, readsFail = 0;
int failStreak = 0;

double minRh = 0, minT = 0; int minN = 0; uint32_t minStart = 0;
double logRh = 0, logT = 0, logRawRh = 0, logRawT = 0; int logN = 0;
int lastSlot = -1; uint32_t lastLogMs = 0, logLines = 0;

bool fsOk = false, logFull = false;
uint32_t lastSample = 0, ledOffAt = 0, printedLines = 0;
String timeSource = "none", serialLine;

// ------------------------------ time ----------------------------------
bool timeValid() { return time(nullptr) > 1700000000; }

int64_t nowMs() {
  struct timeval tv; gettimeofday(&tv, nullptr);
  return (int64_t)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

void setClockMs(int64_t ms, const String& src) {
  struct timeval tv = { (time_t)(ms / 1000), (suseconds_t)((ms % 1000) * 1000) };
  settimeofday(&tv, nullptr);
  timeSource = src;
  lastSlot = -1;
}

String fmtTime(const char* f) {
  if (!timeValid()) return "";
  time_t now = time(nullptr);
  struct tm t; localtime_r(&now, &t);
  char b[40];
  strftime(b, sizeof b, f, &t);
  return String(b);
}

String stamp() { return fmtTime("%Y-%m-%d %H:%M:%S"); }
String prettyNow() { return timeValid() ? fmtTime("%Y-%m-%d %a %H:%M:%S PHT") : String("clock not set"); }

// ------------------------------ helpers -------------------------------
String num(float v, int d = 1) { return isnan(v) ? String("null") : String(v, d); }
void cors() { server.sendHeader("Access-Control-Allow-Origin", "*"); }
void led(uint32_t ms) { digitalWrite(LED_PIN, HIGH); ledOffAt = millis() + ms; }

const char* zoneOf(float rh) { return rh < 40 ? "DRY <40%" : (rh <= 60 ? "OK 40-60%" : "HUMID >60%"); }

void printHeader() {
  Serial.println();
  Serial.println(F("Date        Day  Time (PHT)   RH %   dRH    Temp C  dT     Zone"));
  Serial.println(F("----------  ---  ----------   -----  -----  ------  -----  ----------"));
}

void printReading() {
  if (printedLines % 20 == 0) printHeader();
  printedLines++;
  char d[12] = "--", day[4] = "--", tm_[9] = "--:--:--";
  if (timeValid()) {
    time_t now = time(nullptr);
    struct tm t; localtime_r(&now, &t);
    strftime(d, sizeof d, "%Y-%m-%d", &t);
    strftime(day, sizeof day, "%a", &t);
    strftime(tm_, sizeof tm_, "%H:%M:%S", &t);
  }
  char dRh[8] = "  --", dT[8] = "  --";
  if (!isnan(prevRh)) { snprintf(dRh, sizeof dRh, "%+5.1f", liveRh - prevRh); snprintf(dT, sizeof dT, "%+5.1f", liveT - prevT); }
  Serial.printf("%-10s  %-3s  %-8s     %5.1f  %-5s  %6.1f  %-5s  %s%s\n",
                d, day, tm_, liveRh, dRh, liveT, dT, zoneOf(liveRh),
                timeValid() ? "" : "   (clock not set - open the app)");
}

// ------------------------------ sensing -------------------------------
void sample() {
  float h = dht.readHumidity();
  float t = dht.readTemperature();
  if (isnan(h) || isnan(t) || h < 0 || h > 100) {
    readsFail++;
    if (++failStreak >= 3) { liveRh = NAN; liveT = NAN; }
    Serial.printf("%s  DHT22 read failed (%d in a row) - check wiring: + to 3V3, OUT to GPIO4, - to GND\n",
                  prettyNow().c_str(), failStreak);
    return;
  }
  readsOk++; failStreak = 0;
  prevRh = liveRh; prevT = liveT;
  rawRh = h; rawT = t;
  liveRh = constrain(h + RH_OFFSET, 0.0f, 100.0f);
  liveT = t + T_OFFSET;
  liveMs = millis();
  minRh += liveRh; minT += liveT; minN++;
  logRh += liveRh; logT += liveT; logRawRh += h; logRawT += t; logN++;
  if (PRINT_EVERY_READING) printReading();
  led(40);
}

void closeMinute() {
  if (minN > 0) {
    hist[histHead] = { millis(), (float)(minRh / minN), (float)(minT / minN) };
    histHead = (histHead + 1) % HIST_N;
    if (histCount < HIST_N) histCount++;
    recordsTotal++;
    Serial.printf(">> 1-min average  RH %.1f %%  Temp %.1f C  (%d readings, %d phone(s) connected)\n",
                  minRh / minN, minT / minN, minN, WiFi.softAPgetStationNum());
  }
  minRh = minT = 0; minN = 0;
}

void writeLog() {
  if (logN == 0) return;
  if (fsOk && !logFull) {
    if (LittleFS.usedBytes() > LittleFS.totalBytes() * 0.95) {
      logFull = true;
      Serial.println("Flash log is full - download /log.csv, then clear it");
    } else {
      bool isNew = !LittleFS.exists("/log.csv");
      File f = LittleFS.open("/log.csv", FILE_APPEND);
      if (f) {
        if (isNew) f.println("timestamp,uptime_s,rh_percent,temp_c,rh_raw,temp_raw,samples,time_source");
        f.printf("%s,%lu,%.1f,%.1f,%.1f,%.1f,%d,%s\n", stamp().c_str(), millis() / 1000,
                 logRh / logN, logT / logN, logRawRh / logN, logRawT / logN, logN, timeSource.c_str());
        f.close();
        logLines++;
        Serial.printf(">> LOG #%lu saved  %s  RH %.1f %%  Temp %.1f C  (%d readings averaged)\n", logLines,
                      timeValid() ? stamp().c_str() : "(clock not set)", logRh / logN, logT / logN, logN);
      }
    }
  }
  logRh = logT = logRawRh = logRawT = 0; logN = 0;
}

void logIfDue() {
  if (timeValid()) {
    time_t now = time(nullptr);
    struct tm t; localtime_r(&now, &t);
    int slot = t.tm_hour * 60 + t.tm_min;
    if (t.tm_min % LOG_EVERY_MIN == 0 && slot != lastSlot) {
      lastSlot = slot; lastLogMs = millis();
      writeLog();
    }
  } else if (millis() - lastLogMs >= LOG_EVERY_MIN * 60000UL) {
    lastLogMs = millis();
    writeLog();
  }
}

// --------------------------- serial commands --------------------------
void printStatus() {
  Serial.println();
  Serial.printf("Firmware      %s\n", FW);
  Serial.printf("Clock         %s  (source: %s)\n", prettyNow().c_str(), timeSource.c_str());
  Serial.printf("Uptime        %lu min\n", millis() / 60000);
  Serial.printf("Hotspot       %s / %s  http://%s  phones: %d\n", AP_SSID, AP_PASS,
                WiFi.softAPIP().toString().c_str(), WiFi.softAPgetStationNum());
  Serial.printf("DHT22 reads   %lu ok, %lu failed\n", readsOk, readsFail);
  Serial.printf("Live          RH %s %%  Temp %s C\n", num(liveRh).c_str(), num(liveT).c_str());
  Serial.printf("Flash log     %lu lines, every %u min, %u / %u bytes%s\n", logLines, LOG_EVERY_MIN,
                fsOk ? LittleFS.usedBytes() : 0, fsOk ? LittleFS.totalBytes() : 0, logFull ? "  FULL" : "");
  Serial.println();
}

void printHelp() {
  Serial.println(F("\nCommands (type, then press Enter):"));
  Serial.println(F("  T 2026-12-06 14:30:00   set date & time (Philippine time)"));
  Serial.println(F("  S                       status"));
  Serial.println(F("  L                       print the flash log (CSV)"));
  Serial.println(F("  CLEAR                   erase the flash log"));
  Serial.println(F("  H                       this help\n"));
}

void handleSerialCommand(String cmd) {
  cmd.trim();
  if (!cmd.length()) return;
  String up = cmd; up.toUpperCase();
  if (up.startsWith("T ")) {
    int Y, M, D, h, m, s = 0;
    if (sscanf(cmd.c_str() + 2, "%d-%d-%d %d:%d:%d", &Y, &M, &D, &h, &m, &s) >= 5) {
      struct tm t = {};
      t.tm_year = Y - 1900; t.tm_mon = M - 1; t.tm_mday = D;
      t.tm_hour = h; t.tm_min = m; t.tm_sec = s; t.tm_isdst = 0;
      time_t epoch = mktime(&t);           // TZ is PHT, so this is Philippine time
      setClockMs((int64_t)epoch * 1000, "serial");
      Serial.printf("Clock set: %s\n", prettyNow().c_str());
    } else {
      Serial.println("Format: T 2026-12-06 14:30:00");
    }
  } else if (up == "S") {
    printStatus();
  } else if (up == "L") {
    if (fsOk && LittleFS.exists("/log.csv")) {
      File f = LittleFS.open("/log.csv", FILE_READ);
      Serial.println("\n----- /log.csv -----");
      while (f.available()) Serial.write(f.read());
      f.close();
      Serial.println("----- end -----\n");
    } else {
      Serial.println("The log is empty.");
    }
  } else if (up == "CLEAR") {
    if (fsOk) LittleFS.remove("/log.csv");
    logLines = 0; logFull = false;
    Serial.println("Log erased.");
  } else {
    printHelp();
  }
}

void pollSerial() {
  while (Serial.available()) {
    char ch = Serial.read();
    if (ch == '\n' || ch == '\r') {
      if (serialLine.length()) handleSerialCommand(serialLine);
      serialLine = "";
    } else if (serialLine.length() < 64) {
      serialLine += ch;
    }
  }
}

// ------------------------------ web -----------------------------------
const char PAGE[] PROGMEM = R"HTML(<!doctype html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>Smart Dehumidifier - Room logger</title>
<style>body{margin:0;background:#0a0b0b;color:#f3f5f1;font-family:system-ui,Segoe UI,Roboto,sans-serif}
.w{max-width:520px;margin:auto;padding:22px}.c{background:#141716;border:1px solid #242927;border-radius:22px;padding:20px;margin:14px 0}
.big{font-size:72px;font-weight:300;letter-spacing:-3px;line-height:1}.d{color:#8a908c;font-size:13px}
.pill{display:inline-block;background:#c8f23a;color:#000;border-radius:8px;padding:4px 10px;font-weight:700;font-size:12px}
a.b{display:block;text-align:center;padding:14px;border-radius:14px;text-decoration:none;font-weight:600;margin-top:10px}
.p{background:#c8f23a;color:#000}.s{background:#1c201e;color:#f3f5f1;border:1px solid #242927}
.g{display:grid;grid-template-columns:1fr 1fr;gap:10px}</style></head><body><div class="w">
<div class="d">Smart Dehumidifier</div><h2 style="margin:4px 0 0">Room logger</h2>
<div class="c"><div class="d">Relative humidity</div><div class="big"><span id="rh">--</span><span style="font-size:28px;color:#8a908c"> %</span></div>
<p><span class="pill" id="z">...</span> &nbsp; <span id="t">--</span> &deg;C</p><div class="d" id="info"></div></div>
<div class="c g"><div><div class="d">Reads OK / failed</div><b id="rd">-</b></div><div><div class="d">Log lines</div><b id="ll">-</b></div>
<div><div class="d">ESP32 time</div><b id="tm">-</b></div><div><div class="d">Phones connected</div><b id="pc">-</b></div></div>
<a class="b p" href="/log.csv">Download log (CSV)</a>
<a class="b s" href="#" onclick="if(confirm('Delete the whole log?'))location='/log/clear?confirm=yes';return false">Clear log</a>
</div><script>
function sync(){fetch('/api/time?epoch_ms='+Date.now()+'&src=browser')}sync();setInterval(sync,60000);
async function u(){try{const j=await (await fetch('/api/now')).json();
rh.textContent=j.rh==null?'--':j.rh.toFixed(1);t.textContent=j.temp==null?'--':j.temp.toFixed(1);
z.textContent=j.rh==null?'Sensor error':j.rh<40?'Dry':j.rh<=60?'Within 40-60%':'Humid';
rd.textContent=j.reads_ok+' / '+j.reads_fail;ll.textContent=j.log_lines+' (every '+j.log_every_min+' min)';
tm.textContent=j.time||'not set';pc.textContent=j.clients;
info.textContent='Up '+Math.round(j.uptime_s/60)+' min - '+j.fw}catch(e){}}u();setInterval(u,3000)</script></body></html>)HTML";

void handleNow() {
  String s = "{";
  s += "\"ok\":" + String(failStreak < 3 && !isnan(liveRh) ? "true" : "false");
  s += ",\"rh\":" + num(liveRh) + ",\"temp\":" + num(liveT);
  s += ",\"rh_raw\":" + num(rawRh) + ",\"temp_raw\":" + num(rawT);
  s += ",\"age_s\":" + String(liveMs ? (millis() - liveMs) / 1000 : 0);
  s += ",\"relay\":-1";                                   // no relay fitted in this build
  s += ",\"records\":" + String(recordsTotal) + ",\"interval_s\":60";
  s += ",\"uptime_s\":" + String(millis() / 1000);
  s += ",\"time\":\"" + stamp() + "\",\"time_source\":\"" + timeSource + "\"";
  s += ",\"clients\":" + String(WiFi.softAPgetStationNum());
  s += ",\"reads_ok\":" + String(readsOk) + ",\"reads_fail\":" + String(readsFail);
  s += ",\"log_lines\":" + String(logLines) + ",\"log_every_min\":" + String(LOG_EVERY_MIN);
  s += ",\"log_full\":" + String(logFull ? "true" : "false");
  s += ",\"fw\":\"" + String(FW) + "\"}";
  cors();
  server.send(200, "application/json", s);
}

void handleHistory() {
  cors();
  server.setContentLength(CONTENT_LENGTH_UNKNOWN);
  server.send(200, "application/json", "");
  server.sendContent("{\"interval_s\":60,\"items\":[");
  String chunk;
  uint32_t now = millis();
  int start = (histHead - histCount + HIST_N) % HIST_N;
  for (int i = 0; i < histCount; i++) {
    const Rec& r = hist[(start + i) % HIST_N];
    if (i) chunk += ',';
    chunk += "[" + String((now - r.ms) / 1000) + "," + String(r.rh, 1) + "," + String(r.t, 1) + "]";
    if (chunk.length() > 1200) { server.sendContent(chunk); chunk = ""; }
  }
  chunk += "]}";
  server.sendContent(chunk);
  server.sendContent("");
}

// Phone/browser sends its clock: epoch_ms (Unix milliseconds, UTC) or epoch
// (seconds). Applied when the ESP32 has no time or is off by 0.5 s or more.
void handleTime() {
  cors();
  int64_t ms = 0;
  if (server.hasArg("epoch_ms")) ms = atoll(server.arg("epoch_ms").c_str());
  else if (server.hasArg("epoch")) ms = atoll(server.arg("epoch").c_str()) * 1000LL;
  if (ms < 1700000000000LL) { server.send(400, "application/json", "{\"ok\":false}"); return; }
  bool had = timeValid();
  int64_t drift = had ? ms - nowMs() : 0;   // + means the ESP32 was behind
  bool applied = false;
  if (!had || llabs(drift) >= 500) {
    String src = server.hasArg("src") ? server.arg("src") : "phone";
    setClockMs(ms, src);
    applied = true;
    if (had) Serial.printf("\n*** Clock corrected from %s: %s (was off by %+.1f s) ***\n", src.c_str(), prettyNow().c_str(), drift / 1000.0);
    else Serial.printf("\n*** Clock set from %s: %s ***\n", src.c_str(), prettyNow().c_str());
    printedLines = 0;                       // reprint the table header
  }
  server.send(200, "application/json",
              "{\"ok\":true,\"applied\":" + String(applied ? "true" : "false") +
              ",\"drift_ms\":" + String((long)drift) + ",\"time\":\"" + stamp() + "\"}");
}

void handleLog() {
  cors();
  if (!fsOk || !LittleFS.exists("/log.csv")) {
    server.send(200, "text/csv", "timestamp,uptime_s,rh_percent,temp_c,rh_raw,temp_raw,samples,time_source\n");
    return;
  }
  File f = LittleFS.open("/log.csv", FILE_READ);
  server.sendHeader("Content-Disposition", "attachment; filename=\"room_log.csv\"");
  server.streamFile(f, "text/csv");
  f.close();
}

void handleClear() {
  cors();
  if (server.arg("confirm") == "yes" && fsOk) {
    LittleFS.remove("/log.csv");
    logLines = 0; logFull = false;
    Serial.println("Log cleared (from web)");
  }
  server.sendHeader("Location", "/");
  server.send(303);
}

// ------------------------------ main ----------------------------------
void setup() {
  pinMode(LED_PIN, OUTPUT);
  Serial.begin(115200);
  delay(300);
  setenv("TZ", TZ_PH, 1);
  tzset();
  Serial.printf("\n\n=== Smart Dehumidifier %s ===\n", FW);
  dht.begin();

  fsOk = LittleFS.begin(true);
  if (fsOk && LittleFS.exists("/log.csv")) {
    File f = LittleFS.open("/log.csv", FILE_READ);
    while (f.available()) if (f.read() == '\n') logLines++;
    f.close();
    if (logLines) logLines--;            // header line
  }

  WiFi.mode(WIFI_AP);
  WiFi.softAP(AP_SSID, AP_PASS);

  server.on("/", [] { server.send_P(200, "text/html", PAGE); });
  server.on("/api/now", handleNow);
  server.on("/api/history", handleHistory);
  server.on("/api/time", handleTime);
  server.on("/log.csv", handleLog);
  server.on("/log/clear", handleClear);
  server.onNotFound([] { server.send(404, "text/plain", "Not found"); });
  server.begin();

  printStatus();
  Serial.println(F("Clock is NOT set yet: connect your phone to the hotspot and open the app,"));
  Serial.println(F("or type   T 2026-12-06 14:30:00   here and press Enter.  (H = help)"));

  minStart = lastLogMs = millis();
  sample();
}

void loop() {
  server.handleClient();
  pollSerial();
  uint32_t now = millis();
  if (now - lastSample >= SAMPLE_MS) { lastSample = now; sample(); }
  if (now - minStart >= 60000UL) { minStart = now; closeMinute(); }
  logIfDue();
  if (ledOffAt && (int32_t)(now - ledOffAt) >= 0) { digitalWrite(LED_PIN, LOW); ledOffAt = 0; }
  delay(2);
}
