import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../controller.dart';
import '../theme.dart';
import 'widgets.dart';

/// Two QR codes another phone scans to get the app straight from ESP 2:
/// 1) join the "SmartDehum-ESP32" hotspot, 2) open http://192.168.4.1/app and download the APK
/// (ESP 2 serves it from its SD card, so no internet is needed).
class ShareAppSheet extends StatefulWidget {
  const ShareAppSheet({super.key, required this.c});

  final DehumController c;

  static const ssid = 'SmartDehum-ESP32';
  static const pass = 'dehumidify';

  static Future<void> show(BuildContext context, DehumController c) => showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: AppColors.card,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
        builder: (_) => ShareAppSheet(c: c),
      );

  @override
  State<ShareAppSheet> createState() => _ShareAppSheetState();
}

class _ShareAppSheetState extends State<ShareAppSheet> {
  int step = 0;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final url = 'http://${c.espHost}/app';
    final wifi = 'WIFI:T:WPA;S:${ShareAppSheet.ssid};P:${ShareAppSheet.pass};;';
    final apk = c.device['apk'];
    final (data, title, lines) = step == 0
        ? (
            wifi,
            'Step 1 · Join the hotspot',
            [
              'Open the camera (or Google Lens) on the other phone and scan.',
              'Tap "Connect" to join ${ShareAppSheet.ssid}.',
              'Manual: Wi-Fi ${ShareAppSheet.ssid} · password ${ShareAppSheet.pass}',
            ]
          )
        : (
            url,
            'Step 2 · Download the app',
            [
              'Scan while connected to the hotspot. The browser opens the download page.',
              'Tap Download, open the APK, allow "Install unknown apps" if asked, then Install.',
              'Or type $url in the browser.',
            ]
          );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(
            child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(color: AppColors.border, borderRadius: BorderRadius.circular(4))),
          ),
          const SizedBox(height: 14),
          const Text('Share the app', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(height: 2),
          const Text('Another phone installs it straight from ESP 2. No internet needed.',
              style: TextStyle(color: AppColors.dim, fontSize: 12.5)),
          const SizedBox(height: 14),
          PillTabs(
            labels: const ['1 · Wi-Fi', '2 · Download'],
            icons: const [Icons.wifi_rounded, Icons.download_rounded],
            index: step,
            onChanged: (i) => setState(() => step = i),
          ),
          const SizedBox(height: 16),
          Center(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: Container(
                key: ValueKey(step),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
                child: QrImageView(data: data, size: 220, backgroundColor: Colors.white),
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
          const SizedBox(height: 6),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('•  ', style: TextStyle(color: AppColors.lime)),
                Expanded(child: Text(l, style: const TextStyle(fontSize: 12.5, height: 1.4))),
              ]),
            ),
          if (step == 1 && c.isEsp && apk != true) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.orange.withValues(alpha: .1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.orange.withValues(alpha: .4)),
              ),
              child: Text(
                apk == false
                    ? 'ESP 2 has no app file yet. Copy the APK to its SD card as app.apk, '
                        'or upload it from a laptop at http://${c.espHost}/app/upload'
                    : 'Connect this phone to ESP 2 to check that the app file is on its SD card.',
                style: const TextStyle(fontSize: 12, height: 1.4),
              ),
            ),
          ],
          const SizedBox(height: 14),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.lime,
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: () => step == 0 ? setState(() => step = 1) : Navigator.pop(context),
              child: Text(step == 0 ? 'Next: download QR' : 'Done',
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
          ),
        ]),
      ),
    );
  }
}
