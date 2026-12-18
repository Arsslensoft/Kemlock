import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import 'password_managers.dart';

/// Whether [mapping] names a column that holds a password, a username or an address: without one, no row is a login.
bool mappingReadable(Map<String, int> mapping) => const ['password', 'username', 'url'].any(mapping.containsKey);

/// Which column of a CSV that no known manager wrote is which field, starting from the importer's guess: one choice for each field
/// of [mappingFields], from the file's [header]. A column of no field is left out of the import.
class ImportColumns extends StatelessWidget {
  const ImportColumns({super.key, required this.header, required this.mapping, required this.onChanged, this.enabled = true});

  final List<String> header;

  /// The column chosen for each field, by field name; a field not in it has none.
  final Map<String, int> mapping;
  final ValueChanged<Map<String, int>> onChanged;
  final bool enabled;

  String _columnName(BuildContext context, int index) {
    final name = header[index].trim();
    return name.isEmpty ? context.t('import.columns.unnamed', {'number': index + 1}) : name;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.t('import.columns.body'), style: AppType.caption.copyWith(color: p.textSecondary)),
        for (final field in mappingFields) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<int>(
            key: ValueKey('import-column-$field'),
            isExpanded: true,
            initialValue: mapping[field] ?? -1,
            decoration: InputDecoration(labelText: context.t('import.columns.field.$field')),
            dropdownColor: context.bmc.raised,
            borderRadius: BorderRadius.circular(appRadius),
            style: AppType.body1.copyWith(color: p.text),
            items: [
              DropdownMenuItem<int>(value: -1, child: Text(context.t('import.columns.none'))),
              for (var i = 0; i < header.length; i++) DropdownMenuItem<int>(value: i, child: Text(_columnName(context, i))),
            ],
            onChanged: enabled
                ? (column) {
                    final next = {...mapping};
                    if (column == null || column < 0) {
                      next.remove(field);
                    } else {
                      next[field] = column;
                    }
                    onChanged(next);
                  }
                : null,
          ),
        ],
        if (!mappingReadable(mapping)) ...[
          const SizedBox(height: 10),
          AppAlert(severity: AlertSeverity.warning, child: Text(context.t('import.columns.needed'))),
        ],
      ],
    );
  }
}
