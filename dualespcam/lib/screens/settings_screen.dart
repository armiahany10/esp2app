import 'package:flutter/material.dart';
import '../controller/reader_controller.dart';
import '../models/app_settings.dart';

class SettingsScreen extends StatefulWidget {
  final ReaderController controller;

  const SettingsScreen({super.key, required this.controller});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late ReadingLanguage _language;
  late double _speechRate;
  late double _confidence;
  late bool _enhanceImages;
  late int _eyeRotationDegrees;
  late TextEditingController _ocrKeyController;
  late TextEditingController _eyeIpController;
  late TextEditingController _docIpController;

  @override
  void initState() {
    super.initState();
    final current = widget.controller.settings;
    _language = current.language;
    _speechRate = current.speechRate.clamp(0.25, 0.85);
    _confidence = current.confidenceThreshold.clamp(0.20, 0.85);
    _enhanceImages = current.enhanceImages;
    _eyeRotationDegrees = current.eyeRotationDegrees;
    _ocrKeyController = TextEditingController(text: current.ocrApiKey);
    _eyeIpController = TextEditingController(text: current.manualEyeIp);
    _docIpController = TextEditingController(text: current.manualDocIp);
  }

  @override
  void dispose() {
    _ocrKeyController.dispose();
    _eyeIpController.dispose();
    _docIpController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final updated = widget.controller.settings.copyWith(
      language: _language,
      speechRate: _speechRate,
      confidenceThreshold: _confidence,
      enhanceImages: _enhanceImages,
      eyeRotationDegrees: _eyeRotationDegrees,
      ocrApiKey: _ocrKeyController.text.trim(),
      manualEyeIp: _eyeIpController.text.trim(),
      manualDocIp: _docIpController.text.trim(),
    );

    await widget.controller.updateSettings(updated);
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _startCalibration() async {
    final updated = widget.controller.settings.copyWith(
      language: _language,
      speechRate: _speechRate,
      confidenceThreshold: _confidence,
      enhanceImages: _enhanceImages,
      eyeRotationDegrees: _eyeRotationDegrees,
      ocrApiKey: _ocrKeyController.text.trim(),
      manualEyeIp: _eyeIpController.text.trim(),
      manualDocIp: _docIpController.text.trim(),
    );
    await widget.controller.updateSettings(updated);
    if (mounted) {
      Navigator.of(context).pop();
    }
    await widget.controller.calibrateEye();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Document & Voice Language',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedButton<ReadingLanguage>(
            segments: const [
              ButtonSegment<ReadingLanguage>(
                value: ReadingLanguage.english,
                label: Text('English'),
                icon: Icon(Icons.language),
              ),
              ButtonSegment<ReadingLanguage>(
                value: ReadingLanguage.arabic,
                label: Text('العربية'),
                icon: Icon(Icons.translate),
              ),
            ],
            selected: <ReadingLanguage>{_language},
            onSelectionChanged: (selection) {
              setState(() => _language = selection.first);
            },
          ),
          const SizedBox(height: 20),

          Text(
            'Speech Rate: ${(_speechRate * 100).round()}%',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          Slider(
            value: _speechRate,
            min: 0.25,
            max: 0.85,
            divisions: 12,
            label: '${(_speechRate * 100).round()}%',
            onChanged: (v) => setState(() => _speechRate = v),
          ),
          const SizedBox(height: 12),

          Text(
            'Eye Close Threshold: ${(_confidence * 100).round()}%',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(
            'Lower triggers closed easier; higher is stricter.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Slider(
            value: _confidence,
            min: 0.20,
            max: 0.85,
            divisions: 13,
            label: '${(_confidence * 100).round()}%',
            onChanged: (v) => setState(() => _confidence = v),
          ),
          const SizedBox(height: 12),

          Text(
            'Eye Camera Rotation',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment<int>(value: 0, label: Text('0°')),
              ButtonSegment<int>(value: 90, label: Text('90°')),
              ButtonSegment<int>(value: 180, label: Text('180°')),
              ButtonSegment<int>(value: 270, label: Text('270°')),
            ],
            selected: <int>{_eyeRotationDegrees},
            onSelectionChanged: (selection) {
              setState(() => _eyeRotationDegrees = selection.first);
            },
          ),
          const SizedBox(height: 16),

          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Single-Eye Calibration',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.controller.isEyeCalibrated
                        ? 'Personalized profile active (2s open + 2s closed).'
                        : 'Using Auto-Baseline. Run a quick 4s calibration for best accuracy.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: widget.controller.eyeFrame == null
                              ? null
                              : _startCalibration,
                          icon: const Icon(Icons.center_focus_strong),
                          label: const Text('Calibrate Eye (4s)'),
                        ),
                      ),
                      if (widget.controller.isEyeCalibrated) ...[
                        const SizedBox(width: 8),
                        OutlinedButton(
                          onPressed: () async {
                            await widget.controller.resetEyeCalibration();
                            if (mounted) setState(() {});
                          },
                          child: const Text('Reset to Auto'),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enhance Camera Quality'),
            subtitle: const Text(
              'Fix glare & contrast on Document OCR captures',
            ),
            value: _enhanceImages,
            onChanged: (v) => setState(() => _enhanceImages = v),
          ),
          const SizedBox(height: 16),

          TextField(
            controller: _ocrKeyController,
            decoration: const InputDecoration(
              labelText: 'OCR.space API Key',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.key),
            ),
          ),
          const SizedBox(height: 16),

          Text(
            'Manual Camera IPs (optional fallback)',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _eyeIpController,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Eye Camera IP (leave blank for auto-discovery)',
              hintText: 'e.g. 192.168.43.50',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.visibility),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _docIpController,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Doc Camera IP (leave blank for auto-discovery)',
              hintText: 'e.g. 192.168.43.51',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.document_scanner_outlined),
            ),
          ),
          const SizedBox(height: 16),

          OutlinedButton.icon(
            onPressed: widget.controller.openHotspotSettings,
            icon: const Icon(Icons.wifi_tethering),
            label: const Text('Open Phone Hotspot Settings'),
          ),
          const SizedBox(height: 20),

          FilledButton.icon(
            onPressed: _save,
            icon: const Icon(Icons.save),
            label: const Text('Save Settings'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
      ),
    );
  }
}
