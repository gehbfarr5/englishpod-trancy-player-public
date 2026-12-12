import 'package:flutter/material.dart';

import 'sync_theme.dart';

/// The pairing alphabet excludes ambiguous characters; hardware keyboards and
/// paste still use the same normalization in the containing dialog.
class SyncCodeKeypad extends StatelessWidget {
  const SyncCodeKeypad({
    super.key,
    required this.tokens,
    required this.onCharacter,
    required this.onBackspace,
    required this.canAdd,
    required this.canDelete,
    this.clearsAll = false,
  });

  final SyncPaletteTokens tokens;
  final ValueChanged<String> onCharacter;
  final VoidCallback onBackspace;
  final bool canAdd;
  final bool canDelete;
  final bool clearsAll;

  static const rows = ['23456789', 'QWERTYUP', 'ASDFGHJK', 'ZXCVBNM'];

  @override
  Widget build(BuildContext context) {
    Widget keyButton(String? value) {
      final deleting = value == null;
      final enabled = deleting ? canDelete : canAdd;
      final VoidCallback? action =
          enabled ? (deleting ? onBackspace : () => onCharacter(value)) : null;
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
          child: Semantics(
            button: true,
            enabled: enabled,
            label: deleting ? (clearsAll ? 'Clear pairing code' : 'Delete last character') : value,
            onTap: action,
            child: ExcludeSemantics(
                child: Material(
              color: tokens.surfaceInset,
              borderRadius: BorderRadius.circular(9),
              child: InkWell(
                key: ValueKey(deleting ? 'sync_key_delete' : 'sync_key_$value'),
                borderRadius: BorderRadius.circular(9),
                onTap: action,
                child: Container(
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: tokens.border),
                  ),
                  child: Opacity(
                    opacity: enabled ? 1 : .4,
                    child: deleting
                        ? Icon(Icons.backspace_outlined,
                            size: 17, color: tokens.textPrimary)
                        : Text(value,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: tokens.textPrimary,
                            )),
                  ),
                ),
              ),
            )),
          ),
        ),
      );
    }

    return Column(
      key: const ValueKey('sync_code_keypad'),
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var row = 0; row < rows.length; row++)
          Row(children: [
            for (final character in rows[row].split('')) keyButton(character),
            if (row == rows.length - 1) keyButton(null),
          ]),
      ],
    );
  }
}
