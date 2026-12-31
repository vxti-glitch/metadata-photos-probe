// Dart · field_input.dart · Flutter · same value control for a whole draft and one file
import 'package:flutter/material.dart';

import '../metadata_patch.dart';
import 'inspection.dart';

class FieldInput extends StatelessWidget {
  const FieldInput({
    super.key,
    required this.field,
    required this.controller,
    required this.image,
    required this.controlKey,
    required this.onChanged,
    this.enabled = true,
  });

  final MetadataField field;
  final TextEditingController controller;
  final bool image, enabled;
  final Key controlKey;
  final VoidCallback onChanged;

  Future<int?> _customNumber(BuildContext context) async {
    var value = controller.text;
    final form = GlobalKey<FormState>();
    final limit = field.key == 'flash' ? 127 : 255;
    return showDialog<int>(
      context: context,
      builder: (ctx) {
        void save() {
          if (form.currentState!.validate()) {
            Navigator.pop(ctx, int.parse(value));
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text(field.label),
          content: Form(
            key: form,
            child: TextFormField(
              key: const Key('customCode'),
              initialValue: value,
              autofocus: true,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'EXIF code',
                helperText: '0 to $limit',
              ),
              onChanged: (v) => value = v,
              onFieldSubmitted: (_) => save(),
              validator: (v) {
                final n = int.tryParse(v ?? '');
                if (n == null || n < 0 || n > limit) return 'Use 0 to $limit.';
                return null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(onPressed: save, child: const Text('Use code')),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final k = field.key;
    final choices = MetadataField.options[k];
    final custom = k == 'flash' || k == 'meteringMode';
    final selected = num.tryParse(controller.text);
    final label = field.label;
    final helper = Inspection.explanations[k];
    void select(num? value) {
      if (value == null) return;
      controller.text = value.toString();
      onChanged();
    }

    final date = field.group == 'Dates' || field.group == 'Video dates';
    final fraction =
        field.numeric &&
        !{'iso', 'focalLength35mm', 'meteringMode', 'flash'}.contains(k);
    final hint = k.startsWith('offset')
        ? '+02:00'
        : date
        ? (image && field.group == 'Dates'
              ? 'YYYY:MM:DD HH:mm:ss'
              : 'YYYY-MM-DDTHH:mm:ssZ')
        : k == 'exposureTime'
        ? '1/120'
        : null;
    if (choices != null) {
      final unknown =
          custom &&
          selected != null &&
          selected.isFinite &&
          !choices.containsKey(selected);
      final current = unknown || choices.containsKey(selected)
          ? selected
          : null;
      return Semantics(
        label: label,
        child: InputDecorator(
          isEmpty: current == null,
          decoration: InputDecoration(
            helperText: custom && current != null
                ? 'EXIF code ${current.toInt()}'
                : helper,
            helperMaxLines: 4,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 4,
            ),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<num>(
              key: controlKey,
              value: current,
              isExpanded: true,
              itemHeight: null,
              items: [
                for (final v in choices.entries)
                  DropdownMenuItem(
                    value: v.key,
                    child: Text(
                      v.value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (unknown)
                  DropdownMenuItem(
                    value: selected,
                    child: Text('EXIF code $selected'),
                  ),
                if (custom)
                  const DropdownMenuItem(
                    value: -1,
                    child: Text('Enter EXIF code…'),
                  ),
              ],
              hint: const Text('Choose a value'),
              onChanged: enabled
                  ? (value) async {
                      if (value != -1) {
                        select(value);
                        return;
                      }
                      final result = await _customNumber(context);
                      if (context.mounted && result != null) select(result);
                    }
                  : null,
            ),
          ),
        ),
      );
    }
    return TextField(
      key: controlKey,
      enabled: enabled,
      controller: controller,
      textInputAction: TextInputAction.done,
      enableSuggestions: false,
      autocorrect: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      onChanged: (_) => onChanged(),
      minLines: 1,
      maxLines: {'comments', 'description', 'keywords'}.contains(k) ? 4 : 1,
      decoration: InputDecoration(
        labelText: label,
        isDense: true,
        hintText: hint,
        errorText: field.encodingIssue(controller.text, image: image),
        errorMaxLines: 5,
        helperMaxLines: 5,
        helperText: helper,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      ),
      // The iOS decimal pad omits the slash and may omit the negative sign.
      keyboardType: date || fraction
          ? TextInputType.text
          : field.numeric
          ? TextInputType.number
          : TextInputType.text,
    );
  }
}
