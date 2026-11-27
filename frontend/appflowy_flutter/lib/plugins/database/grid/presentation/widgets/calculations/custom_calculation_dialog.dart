import 'package:appflowy/generated/locale_keys.g.dart';
import 'package:appflowy/shared/editor_surface_style.dart';
import 'package:appflowy_backend/protobuf/flowy-error/errors.pb.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/material.dart';

class CustomCalculationDialog extends StatefulWidget {
  const CustomCalculationDialog({
    super.key,
    required this.initialFormula,
    required this.onSave,
  });

  final String initialFormula;
  final Future<FlowyError?> Function(String formula) onSave;

  @override
  State<CustomCalculationDialog> createState() =>
      _CustomCalculationDialogState();
}

class _CustomCalculationDialogState extends State<CustomCalculationDialog> {
  late final _controller = TextEditingController(text: widget.initialFormula);
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final formula = _controller.text.trim();
    if (formula.isEmpty) {
      setState(() => _error = LocaleKeys.grid_formula_required.tr());
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final error = await widget.onSave(formula);
    if (!mounted) return;
    if (error == null) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = error.msg;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        backgroundColor: EditorSurfaceStyle.canvasBackground(context),
        surfaceTintColor: Colors.transparent,
        title: Text(LocaleKeys.grid_formula_customCalculation.tr()),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _controller,
                  autofocus: true,
                  enabled: !_saving,
                  minLines: 2,
                  maxLines: 5,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: LocaleKeys.grid_formula_label.tr(),
                    errorText: _error,
                    errorMaxLines: 4,
                    border: const OutlineInputBorder(),
                  ),
                  onChanged: (_) {
                    if (_error != null) setState(() => _error = null);
                  },
                ),
                const SizedBox(height: 12),
                Text(
                  LocaleKeys.grid_formula_calculationHelp.tr(),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
            child: Text(LocaleKeys.button_cancel.tr()),
          ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child: Text(LocaleKeys.button_save.tr()),
          ),
        ],
      ),
    );
  }
}
