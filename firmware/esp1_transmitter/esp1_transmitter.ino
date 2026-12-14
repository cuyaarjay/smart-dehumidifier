/*
  Smart Dehumidifier — ESP 1 (Transmitter / sensor node)          firmware esp1-tx 2.0
  -------------------------------------------------------------------------------------
  Board : ESP32 Dev Module   (FQBN esp32:esp32:esp32)
  Sensor: DHT22 3-pin   + -> 3V3   OUT -> GPIO4   - -> GND
          Mount the DHT22 OUTSIDE the box on a 15-20 cm cable, BELOW the box (heat rises).
  Power : 5 V DC adaptor (1 A or more)

  How it works (no buttons, no commands needed)
   - Takes ONE reading every minute, lined up to the clock (08:00:00, 08:01:00, ...),
     24 hours a day, for as long as it has power.
   - Between readings it is in deep sleep (~2 s awake per minute), so it does not warm
     up the sensor.
   - Every reading is kept in memory (up to 3 hours) until ESP 2 confirms it. If the
     link drops, the missed minutes are sent later ("backfill"): no gaps in the log.
   - Finds ESP 2 by itself (scans for the hotspot "SmartDehum-ESP32" and pairs on the
     first reply). ESP-NOW long-range mode.
   - Commands from the phone app (re-pair, restart, rescan) arrive with ESP 2's reply.

  Serial Monitor (bench only, 115200): right after power-on/reset it stays awake for
  30 s and sends every 10 s:  S = status   U = forget ESP 2   H = help
*/
#include <WiFi.h>
#include <esp_now.h>
#include <esp_wifi.h>
#include <esp_mac.h>
#include <esp_sleep.h>
#include <Preferences.h>
#include <DHT.h>
#include <time.h>
#include <sys/time.h>

#define FW_MAJOR        2
#define FW_MINOR        3
#define DHT_PIN         4
#define LED_PIN         2
#define LONG_RANGE      0          // must match ESP 2
#define BUF_N           180        // readings kept until ESP 2 confirms them (3 h)
#define BACKLOG_PER_WAKE 12        // old readings sent per wake (catches up 3 h in ~15 min)
#define RESCAN_AFTER    3          // minutes without any ACK -> scan for ESP 2's channel
#define AWAKE_ON_POWERUP_MS 30000

const char*   ESP2_SSID   = "SmartDehum-ESP32";
const uint8_t BROADCAST[6] = {0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF};
const uint32_t MAGIC       = 0x32484453;   // "SDH2"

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

// ---- kept through deep sleep (RTC memory) ----
struct Rec { uint32_t epoch; int16_t rh10; int16_t t10; };
RTC_DATA_ATTR uint32_t rtcMagic = 0;
RTC_DATA_ATTR uint8_t  channel = 1;
RTC_DATA_ATTR uint8_t  peerMac[6];
RTC_DATA_ATTR bool     paired = false;
RTC_DATA_ATTR uint32_t seq = 0, readsOk = 0, readsFail = 0, wakes = 0, bootCount = 0;
RTC_DATA_ATTR uint32_t missed = 0, lastSyncEpoch = 0;
RTC_DATA_ATTR uint8_t  relayState = 255;
RTC_DATA_ATTR Rec      buf[BUF_N];
RTC_DATA_ATTR uint16_t bufHead = 0, bufCount = 0;

DHT dht(DHT_PIN, DHT22);
Preferences prefs;

volatile bool     ackIn = false;
volatile uint32_t ackSeq = 0, ackRecEpoch = 0, ackEpoch = 0;
volatile uint8_t  ackRelay = 255, ackCmd = CMD_NONE;
uint8_t           ackMac[6];

void onRecv(const esp_now_recv_info_t* info, const uint8_t* data, int len) {
  if (len != sizeof(AckMsg)) return;
  AckMsg a; memcpy(&a, data, sizeof a);
  if (a.magic != MAGIC || a.type != MSG_ACK) return;
  memcpy(ackMac, info->src_addr, 6);
  ackSeq = a.seq; ackRecEpoch = a.recEpoch; ackEpoch = a.epoch; ackRelay = a.relay;
  if (a.cmd) ackCmd = a.cmd;
  ackIn = true;
}

String macStr(const uint8_t* m) {
  char b[18]; snprintf(b, sizeof b, "%02X:%02X:%02X:%02X:%02X:%02X", m[0], m[1], m[2], m[3], m[4], m[5]); return b;
}
bool timeValid() { return time(nullptr) > 1700000000; }
String nowStr() {
  if (!timeValid()) return "--:--:--";
  time_t t = time(nullptr); struct tm tm; localtime_r(&t, &tm);
  char b[24]; strftime(b, sizeof b, "%Y-%m-%d %H:%M:%S", &tm); return b;
}

void addPeer(const uint8_t* mac) {
  if (esp_now_is_peer_exist(mac)) esp_now_del_peer(mac);
  esp_now_peer_info_t p = {};
  memcpy(p.peer_addr, mac, 6);
  p.channel = 0; p.ifidx = WIFI_IF_STA; p.encrypt = false;
  esp_now_add_peer(&p);
#if LONG_RANGE
  esp_now_rate_config_t rc = {};
  rc.phymode = WIFI_PHY_MODE_LR; rc.rate = WIFI_PHY_RATE_LORA_250K;
  esp_now_set_peer_rate_config(mac, &rc);
#endif
}

void setChannel(uint8_t ch) {
  channel = ch;
  esp_wifi_set_promiscuous(true);
  esp_wifi_set_channel(channel, WIFI_SECOND_CHAN_NONE);
  esp_wifi_set_promiscuous(false);
}

void findChannel() {
  Serial.printf("Searching for ESP 2 hotspot \"%s\"...\n", ESP2_SSID);
  int n = WiFi.scanNetworks(false, true, false, 120);
  int found = -1, best = -200;
  for (int i = 0; i < n; i++)
    if (WiFi.SSID(i) == ESP2_SSID && WiFi.RSSI(i) > best) { best = WiFi.RSSI(i); found = i; }
  if (found >= 0) { Serial.printf("  found on channel %d (%d dBm)\n", WiFi.channel(found), best); setChannel(WiFi.channel(found)); }
  else { Serial.printf("  not found, staying on channel %d\n", channel); setChannel(channel); }
  WiFi.scanDelete();
  prefs.putUChar("ch", channel);
}

String myMac() {                                // reads the factory MAC directly (works before Wi-Fi starts)
  uint8_t m[6]; esp_read_mac(m, ESP_MAC_WIFI_STA); return macStr(m);
}

void radioOn() {
  WiFi.persistent(false);                       // never reuse Wi-Fi settings saved by older firmware
  WiFi.mode(WIFI_STA);
  WiFi.disconnect();
  esp_wifi_set_protocol(WIFI_IF_STA, WIFI_PROTOCOL_11B | WIFI_PROTOCOL_11G | WIFI_PROTOCOL_11N
#if LONG_RANGE
                                     | WIFI_PROTOCOL_LR
#endif
  );
  esp_wifi_set_max_tx_power(60);              // 15 dBm: smaller current burst at radio start (19.5 dBm caused brownout restarts)
  setChannel(channel);
  if (esp_now_init() != ESP_OK) { Serial.println("ESP-NOW init failed - restarting"); delay(1000); ESP.restart(); }
  esp_now_register_recv_cb(onRecv);
  addPeer(BROADCAST);
  if (paired) addPeer(peerMac);
}

// ---- buffer of unconfirmed readings ----
void bufAdd(uint32_t e, float rh, float t) {
  buf[bufHead] = { e, (int16_t)lroundf(rh * 10), (int16_t)lroundf(t * 10) };
  bufHead = (bufHead + 1) % BUF_N;
  if (bufCount < BUF_N) bufCount++;
}
int bufIndex(int i) { return (bufHead - bufCount + i + BUF_N) % BUF_N; }   // i = 0 is the oldest
void bufRemoveEpoch(uint32_t e) {          // confirmed by ESP 2: mark as sent (epoch 0), then drop sent ones from the oldest end
  for (int i = 0; i < bufCount; i++) { Rec& r = buf[bufIndex(i)]; if (r.epoch == e) r.epoch = 0; }
  while (bufCount && buf[bufIndex(0)].epoch == 0) bufCount--;
}
int pendingCount() { int n = 0; for (int i = 0; i < bufCount; i++) if (buf[bufIndex(i)].epoch) n++; return n; }

// After a long time without ESP 2, the sleep clock may drift. When the real time comes back,
// stretch the buffered timestamps by the same amount (linear correction).
void correctBuffered(uint32_t oldNow, uint32_t realNow) {
  long drift = (long)realNow - (long)oldNow;
  if (labs(drift) < 2 || !lastSyncEpoch || oldNow <= lastSyncEpoch) return;
  for (int i = 0; i < bufCount; i++) {
    Rec& r = buf[bufIndex(i)];
    if (!r.epoch || r.epoch <= lastSyncEpoch) continue;
    r.epoch += (uint32_t)(drift * (double)(r.epoch - lastSyncEpoch) / (oldNow - lastSyncEpoch));
  }
  Serial.printf("Clock corrected by %+ld s; buffered readings adjusted\n", drift);
}

// Handle an ACK: time, pairing, confirmation, command. Returns the command (if any).
uint8_t takeAck() {
  ackIn = false;
  missed = 0; relayState = ackRelay;
  if (ackEpoch > 1700000000) {
    uint32_t mine = time(nullptr);
    if (!timeValid() || labs((long)mine - (long)ackEpoch) > 1) {
      if (timeValid()) correctBuffered(mine, ackEpoch);
      struct timeval tv = { (time_t)ackEpoch, 500000 }; settimeofday(&tv, nullptr);
    }
    lastSyncEpoch = ackEpoch;
  }
  if (!paired || memcmp(peerMac, ackMac, 6) != 0) {
    memcpy(peerMac, ackMac, 6); paired = true;
    addPeer(peerMac);
    prefs.putBytes("peer", peerMac, 6); prefs.putUChar("ch", channel);
    Serial.printf("*** Paired with ESP 2 %s on channel %d ***\n", macStr(peerMac).c_str(), channel);
  }
  if (ackRecEpoch) bufRemoveEpoch(ackRecEpoch);
  uint8_t c = ackCmd; ackCmd = CMD_NONE;
  return c;
}

bool sendWait(const ReadingMsg& m, uint32_t waitMs) {
  ackIn = false;
  if (esp_now_send(paired ? peerMac : BROADCAST, (const uint8_t*)&m, sizeof m) != ESP_OK) return false;
  uint32_t t0 = millis();
  while (millis() - t0 < waitMs) { if (ackIn && ackSeq == m.seq) return true; delay(2); }
  return false;
}

ReadingMsg makeMsg(uint8_t flags, uint32_t epoch, float rh, float t, bool ok) {
  ReadingMsg m = { MAGIC, MSG_READING, 1, flags, ++seq, epoch, rh, t, (uint8_t)ok,
                   wakes * 60, bootCount, readsOk, readsFail, (uint16_t)pendingCount(), channel, FW_MAJOR, FW_MINOR };
  return m;
}

// Read the DHT22 (up to 3 tries, 2.1 s apart as the sensor needs).
bool readDht(float& h, float& t) {
  for (int i = 0; i < 3; i++) {
    if (i) delay(2100);
    h = dht.readHumidity(); t = dht.readTemperature();
    if (!isnan(h) && !isnan(t) && h >= 0 && h <= 100 && t > -40 && t < 80) return true;
  }
  return false;
}

// One cycle: read, send live + backlog, handle the reply. Returns a command from ESP 2.
uint8_t cycle(bool printHeader) {
  float h = NAN, t = NAN;
  bool ok = readDht(h, t);
  if (ok) readsOk++; else readsFail++;
  uint32_t e = timeValid() ? (uint32_t)time(nullptr) : 0;
  if (ok && e) bufAdd(e, h, t);

  uint8_t cmd = CMD_NONE;
  ReadingMsg live = makeMsg(e ? FLAG_TIME : 0, e, ok ? h : NAN, ok ? t : NAN, ok);
  bool got = sendWait(live, 600);
  if (!got) got = sendWait(live, 600);                        // one retry
  if (got) { cmd = takeAck(); if (ok && e) bufRemoveEpoch(e); }
  else missed++;

  // send older readings ESP 2 has not confirmed yet (oldest first)
  int sent = 0;
  if (got) {
    for (int i = 0; i < bufCount && sent < BACKLOG_PER_WAKE; i++) {
      Rec r = buf[bufIndex(i)];
      if (!r.epoch || r.epoch == e) continue;
      ReadingMsg m = makeMsg(FLAG_BACKFILL | FLAG_TIME, r.epoch, r.rh10 / 10.0f, r.t10 / 10.0f, true);
      if (sendWait(m, 250)) { uint8_t c = takeAck(); if (c) cmd = c; sent++; } else break;
    }
  }
  if (printHeader) Serial.println("Time (PHT)           RH %    Temp C   Link              Buffered");
  Serial.printf("%-19s  %5s   %5s    %-16s  %d%s\n", nowStr().c_str(),
                ok ? String(h, 1).c_str() : "---", ok ? String(t, 1).c_str() : "---",
                got ? (paired ? "ESP 2 OK" : "paired") : (paired ? "no reply" : "waiting for ESP 2"),
                pendingCount(), sent ? (" (+" + String(sent) + " sent)").c_str() : "");
  if (!ok) Serial.println("  << DHT22 read failed: check wiring on GPIO4");
  if (missed >= RESCAN_AFTER && missed % RESCAN_AFTER == 0) findChannel();
  return cmd;
}

void runCommand(uint8_t cmd) {
  if (cmd == CMD_REPAIR) { Serial.println("App: re-pair with ESP 2"); prefs.remove("peer"); paired = false; }
  else if (cmd == CMD_RESCAN) { Serial.println("App: rescan channel"); findChannel(); }
  else if (cmd == CMD_RESTART) { Serial.println("App: restart"); delay(100); rtcMagic = 0; ESP.restart(); }
}

void printStatus() {
  Serial.println("\n---------------- ESP 1 status ----------------");
  Serial.printf("Firmware      : esp1-tx %d.%d\n", FW_MAJOR, FW_MINOR);
  Serial.printf("This board    : %s  (ESP 1)\n", myMac().c_str());
  Serial.printf("ESP 2         : %s\n", paired ? (macStr(peerMac) + "  (paired)").c_str() : "not paired yet (broadcasting)");
  Serial.printf("Wi-Fi channel : %d\n", channel);
  Serial.printf("Power-ons     : %lu\n", (unsigned long)bootCount);
  Serial.printf("DHT22 reads   : %lu ok, %lu failed\n", (unsigned long)readsOk, (unsigned long)readsFail);
  Serial.printf("Unsent        : %d readings\n", pendingCount());
  Serial.printf("Time (PHT)    : %s\n", nowStr().c_str());
  Serial.println("----------------------------------------------\n");
}

// Sleep until the next whole minute (08:01:00, 08:02:00, ...).
void sleepToNextMinute() {
  uint64_t us = 60000000ULL;
  if (timeValid()) {
    struct timeval tv; gettimeofday(&tv, nullptr);
    uint64_t intoMin = (uint64_t)(tv.tv_sec % 60) * 1000000ULL + tv.tv_usec;
    us = 60000000ULL - intoMin;
    if (us < 5000000ULL) us += 60000000ULL;       // too close: skip to the following minute
  } else {
    us = 60000000ULL - (uint64_t)millis() * 1000ULL % 60000000ULL;
  }
  esp_now_deinit();
  WiFi.mode(WIFI_OFF);
  digitalWrite(LED_PIN, LOW);
  Serial.flush();
  esp_sleep_enable_timer_wakeup(us);
  esp_deep_sleep_start();
}

void setup() {
  setCpuFrequencyMhz(80);
  Serial.begin(115200);
  pinMode(LED_PIN, OUTPUT); digitalWrite(LED_PIN, LOW);
  dht.begin();
  setenv("TZ", "PHT-8", 1); tzset();
  prefs.begin("esp1", false);

  bool fromSleep = esp_sleep_get_wakeup_cause() == ESP_SLEEP_WAKEUP_TIMER && rtcMagic == MAGIC;
  if (!fromSleep) {
    // power-on or reset: start fresh, but remember ESP 2 and count the power-on
    rtcMagic = MAGIC; bufHead = bufCount = 0; missed = 0; wakes = 0;
    bootCount = prefs.getUInt("boots", 0) + 1; prefs.putUInt("boots", bootCount);
    paired = prefs.getBytesLength("peer") == 6;
    if (paired) prefs.getBytes("peer", peerMac, 6);
    channel = prefs.getUChar("ch", 1);
    delay(500);
    Serial.printf("\n\n===== Smart Dehumidifier - ESP 1 Transmitter (esp1-tx %d.%d) =====\n", FW_MAJOR, FW_MINOR);
    WiFi.mode(WIFI_STA);
    Serial.printf("This board (ESP 1) MAC: %s   power-on #%lu\n", myMac().c_str(), (unsigned long)bootCount);
    findChannel();
    radioOn();
    Serial.println(paired ? ("Saved ESP 2: " + macStr(peerMac)).c_str() : "No ESP 2 saved - broadcasting until ESP 2 replies");
    Serial.println("Awake for 30 s (commands: S status, U forget ESP 2, H help), then one reading per minute in deep sleep.\n");
    delay(1500);                                   // DHT22 warm-up
    uint32_t t0 = millis(), lastSend = 0; bool first = true;
    while (millis() - t0 < AWAKE_ON_POWERUP_MS) {
      if (!lastSend || millis() - lastSend >= 10000) { lastSend = millis(); runCommand(cycle(first)); first = false; }
      if (Serial.available()) {
        char c = toupper(Serial.read()); while (Serial.available()) Serial.read();
        if (c == 'S') printStatus();
        else if (c == 'U') { prefs.remove("peer"); if (paired) esp_now_del_peer(peerMac); paired = false; Serial.println("*** ESP 2 forgotten ***"); }
        else if (c == 'H') Serial.println("S = status   U = forget ESP 2 and pair again   H = help");
      }
      digitalWrite(LED_PIN, (millis() / 250) & 1);
      delay(10);
    }
    Serial.println("Going to deep sleep: one reading per minute from now on.");
    sleepToNextMinute();
  }

  // ---- normal wake (every minute) ----
  wakes++;
  radioOn();
  runCommand(cycle(wakes % 30 == 1));
  sleepToNextMinute();
}

void loop() {}
