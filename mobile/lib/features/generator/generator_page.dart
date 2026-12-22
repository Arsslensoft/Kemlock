import 'package:material_ui/material_ui.dart';

import '../../app/shell_page.dart';
import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../logins/login_edit_sheet.dart';
import 'generator_body.dart';

/// The Generator tab: the controls of the generator sheet on a full page. Its main button, "Save as login", opens a new login with
/// the password or username in place. Opening the page makes a password on this phone and asks no service for anything.
class GeneratorPage extends StatelessWidget {
  const GeneratorPage({super.key});

  @override
  Widget build(BuildContext context) => ShellPage(
    children: [
      // The room above the title that Settings leaves too
      const SizedBox(height: 40),
      PageTitle(title: context.t('nav.generator')),
      const SizedBox(height: 16),
      GeneratorBody(
        page: true,
        onUse: (mode, value) => showLoginEditSheet(
          context,
          password: mode == GeneratorMode.password ? value : null,
          username: mode == GeneratorMode.username ? value : null,
        ),
      ),
    ],
  );
}
