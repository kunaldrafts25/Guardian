import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:guardian/core/services/sos_service.dart';
import 'package:guardian/core/utils/validation_utils.dart';

const indiaEmergencyNumber = '112';

class EmergencyDialerButton extends StatelessWidget {
  const EmergencyDialerButton({super.key, required this.savedNumber});

  final String savedNumber;

  @override
  Widget build(BuildContext context) {
    final number = savedNumber.isEmpty ? indiaEmergencyNumber : savedNumber;
    return OutlinedButton.icon(
      onPressed: () => dialLocalEmergencyNumber(
        context,
        savedNumber: number,
        openDialer: (target) =>
            SosService.instance.callEmergencyServices(number: target),
      ),
      icon: const Icon(Icons.call_outlined),
      label: Text(savedNumber.isEmpty
          ? 'Call 112 (India)'
          : emergencyCallLabel(number)),
    );
  }
}

String emergencyCallLabel(String number) => switch (number) {
      '' => 'Call emergency services',
      indiaEmergencyNumber => 'Call 112',
      _ => 'Call emergency services ($number)',
    };

Future<String?> pickEmergencyNumber(BuildContext context,
        {String confirmLabel = 'Use number'}) =>
    showDialog<String>(
      context: context,
      builder: (_) => _EmergencyNumberPicker(confirmLabel: confirmLabel),
    );

Future<void> dialLocalEmergencyNumber(
  BuildContext context, {
  required String savedNumber,
  required Future<bool> Function(String number) openDialer,
}) async {
  final number = ValidationUtils.normalizeEmergencyNumber(savedNumber) ??
      await pickEmergencyNumber(context, confirmLabel: 'Open dialer');
  if (!context.mounted || number == null) return;
  final opened = await openDialer(number);
  if (!opened && context.mounted) {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Open your phone app'),
        content: SelectableText('Dial $number using your phone.'),
        actions: [
          TextButton(
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: number));
                if (context.mounted) Navigator.pop(context);
              } on PlatformException {
                // The number remains selectable if the clipboard is unavailable.
              }
            },
            child: const Text('Copy number'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }
}

class _EmergencyNumberPicker extends StatefulWidget {
  const _EmergencyNumberPicker({required this.confirmLabel});

  final String confirmLabel;

  @override
  State<_EmergencyNumberPicker> createState() => _EmergencyNumberPickerState();
}

class _EmergencyNumberPickerState extends State<_EmergencyNumberPicker> {
  static const _numbers = {
    'India and European Union': '112',
    'United States': '911',
    'United Kingdom': '999',
    'Australia': '000',
    'New Zealand': '111',
  };

  final _form = GlobalKey<FormState>();
  String _number = '';

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.pop(context, ValidationUtils.normalizeEmergencyNumber(_number));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        scrollable: true,
        title: const Text('Local emergency number'),
        content: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Choose or enter the number for where you are now.'),
              for (final entry in _numbers.entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${entry.key} (${entry.value})'),
                  onTap: () => Navigator.pop(context, entry.value),
                ),
              TextFormField(
                decoration:
                    const InputDecoration(labelText: 'Other local number'),
                keyboardType: TextInputType.phone,
                textInputAction: TextInputAction.done,
                onChanged: (value) => _number = value,
                onFieldSubmitted: (_) => _submit(),
                validator: (value) =>
                    ValidationUtils.normalizeEmergencyNumber(value) == null
                        ? 'Enter a valid local emergency number.'
                        : null,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(onPressed: _submit, child: Text(widget.confirmLabel)),
        ],
      );
}
