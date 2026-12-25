import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:local_folder_mirror/local_folder_mirror.dart';
import 'package:path_provider/path_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'local_folder_mirror example',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const MirrorHomePage(),
    );
  }
}

class MirrorHomePage extends StatefulWidget {
  const MirrorHomePage({super.key});

  @override
  State<MirrorHomePage> createState() => _MirrorHomePageState();
}

class _MirrorHomePageState extends State<MirrorHomePage> {
  LocalFolderMirror? _mirror;
  List<LocalFolderGrant> _folders = const <LocalFolderGrant>[];
  LocalFolderGrant? _selected;
  List<String> _files = const <String>[];
  List<PendingEdit> _pending = const <PendingEdit>[];
  String? _editingPath;
  final TextEditingController _editor = TextEditingController();
  String _status = 'Pick a folder to create an incremental local mirror.';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final docs = await getApplicationDocumentsDirectory();
    final sep = Platform.pathSeparator;
    final mirror = LocalFolderMirror(
      mirrorRoot: '${docs.path}${sep}local_folder_mirror',
      folderStore: JsonFileFolderStore(
        File('${docs.path}${sep}local_folders.json'),
      ),
    );
    final folders = await mirror.listFolders();
    if (!mounted) return;
    setState(() {
      _mirror = mirror;
      _folders = folders;
      _selected = folders.isEmpty ? null : folders.first;
    });
    if (_selected != null) await _refreshSelected();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error) {
      if (mounted) setState(() => _status = 'Error: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reloadFolders({String? selectName}) async {
    final mirror = _mirror;
    if (mirror == null) return;
    final folders = await mirror.listFolders();
    final selected = folders.isEmpty
        ? null
        : folders.firstWhere(
            (folder) => folder.name == selectName,
            orElse: () => folders.first,
          );
    if (!mounted) return;
    setState(() {
      _folders = folders;
      _selected = selected;
      _editingPath = null;
    });
    if (selected != null) await _refreshSelected();
  }

  Future<void> _refreshSelected() async {
    final mirror = _mirror;
    final folder = _selected;
    if (mirror == null || folder == null) {
      if (mounted) {
        setState(() {
          _files = const <String>[];
          _pending = const <PendingEdit>[];
        });
      }
      return;
    }
    final manifest = await mirror.manifest(folder);
    final pending = await mirror.pendingEdits(folder);
    if (!mounted) return;
    setState(() {
      _files = manifest.files.keys.toList()..sort();
      _pending = pending;
    });
  }

  Future<void> _pick() async {
    final mirror = _mirror;
    if (mirror == null) return;
    final added = await mirror.pickAndAddFolder();
    if (added == null) {
      setState(() => _status = 'Folder picker was cancelled.');
      return;
    }
    await _reloadFolders(selectName: added.name);
    setState(() => _status = 'Added "${added.name}" and ran initial sync.');
  }

  Future<void> _sync() async {
    final mirror = _mirror;
    final folder = _selected;
    if (mirror == null || folder == null) return;
    final report = await mirror.sync(folder);
    await _refreshSelected();
    setState(() {
      _status = report.sourceAvailable
          ? 'Sync: ${report.copied} copied, ${report.unchanged} unchanged, '
              '${report.pruned} pruned, ${report.retried} written back, '
              '${report.retryFailed} failed, ${report.conflicts} conflicts.'
          : 'Source unavailable; existing mirror preserved.';
    });
  }

  Future<void> _retry() async {
    final mirror = _mirror;
    final folder = _selected;
    if (mirror == null || folder == null) return;
    final report = await mirror.retryPending(folder);
    await _refreshSelected();
    setState(() {
      _status = report.sourceAvailable
          ? 'Retry: ${report.succeeded} succeeded, ${report.failed} failed '
              '(${report.conflicts} conflicts).'
          : 'Source unavailable; pending edits kept.';
    });
  }

  Future<void> _openFile(String relativePath) async {
    final mirror = _mirror;
    final folder = _selected;
    if (mirror == null || folder == null) return;
    final sep = Platform.pathSeparator;
    final file = File(
      '${mirror.mirrorDirectoryFor(folder).path}$sep'
      '${relativePath.replaceAll('/', sep)}',
    );
    final bytes = await file.readAsBytes();
    if (!mounted) return;
    setState(() {
      _editingPath = relativePath;
      _editor.text = utf8.decode(bytes, allowMalformed: true);
    });
  }

  Future<void> _save() async {
    final mirror = _mirror;
    final folder = _selected;
    final path = _editingPath;
    if (mirror == null || folder == null || path == null) return;
    final result =
        await mirror.saveEdit(folder, path, utf8.encode(_editor.text));
    await _refreshSelected();
    setState(() {
      if (result.ok) {
        _status = 'Saved "$path" to mirror and source.';
      } else if (result.pending) {
        _status =
            'Saved "$path" to mirror; write-back queued (${result.error}).';
      } else {
        _status = 'Save failed: ${result.error}.';
      }
    });
  }

  Future<void> _resolve(PendingEdit edit, ConflictResolution resolution) async {
    final mirror = _mirror;
    final folder = _selected;
    if (mirror == null || folder == null) return;
    final result = await mirror.resolveConflict(
      folder,
      edit.relativePath,
      resolution,
    );
    await _refreshSelected();
    setState(() {
      _status = result.ok
          ? 'Resolved "${edit.relativePath}" (${resolution.name}).'
          : 'Resolve failed: ${result.error}.';
    });
  }

  Future<void> _removeFolder() async {
    final mirror = _mirror;
    final folder = _selected;
    if (mirror == null || folder == null) return;
    await mirror.removeFolder(folder);
    await _reloadFolders();
    setState(() => _status = 'Removed "${folder.name}" (source untouched).');
  }

  @override
  Widget build(BuildContext context) {
    final mirror = _mirror;
    if (mirror == null) {
      return const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      );
    }
    final folder = _selected;
    return Scaffold(
      appBar: AppBar(title: const Text('local_folder_mirror')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              FilledButton.icon(
                onPressed: _busy ? null : () => _run(_pick),
                icon: const Icon(Icons.folder_open),
                label: const Text('Pick folder'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || folder == null ? null : () => _run(_sync),
                icon: const Icon(Icons.sync),
                label: const Text('Sync'),
              ),
              OutlinedButton.icon(
                onPressed: _busy || folder == null ? null : () => _run(_retry),
                icon: const Icon(Icons.upload),
                label: const Text('Retry pending'),
              ),
              OutlinedButton.icon(
                onPressed:
                    _busy || folder == null ? null : () => _run(_removeFolder),
                icon: const Icon(Icons.delete_outline),
                label: const Text('Remove'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_folders.isNotEmpty)
            DropdownButton<LocalFolderGrant>(
              isExpanded: true,
              value: _folders.contains(folder) ? folder : null,
              items: <DropdownMenuItem<LocalFolderGrant>>[
                for (final item in _folders)
                  DropdownMenuItem<LocalFolderGrant>(
                    value: item,
                    child: Text('${item.name} (${item.uri})'),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) {
                      setState(() {
                        _selected = value;
                        _editingPath = null;
                      });
                      _run(_refreshSelected);
                    },
            ),
          const SizedBox(height: 8),
          Text(_status, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 16),
          if (_pending.isNotEmpty) ...<Widget>[
            Text('Pending write-back',
                style: Theme.of(context).textTheme.titleMedium),
            for (final edit in _pending)
              Card(
                child: ListTile(
                  title: Text(edit.relativePath),
                  subtitle: Text(
                    edit.conflict
                        ? 'Conflict: source changed since base snapshot'
                        : edit.isMove
                            ? 'Move from ${edit.moveFrom}'
                            : 'Waiting to write back',
                  ),
                  trailing: edit.conflict
                      ? Wrap(
                          spacing: 4,
                          children: <Widget>[
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => _run(
                                        () => _resolve(
                                          edit,
                                          ConflictResolution.keepSource,
                                        ),
                                      ),
                              child: const Text('Keep source'),
                            ),
                            TextButton(
                              onPressed: _busy
                                  ? null
                                  : () => _run(
                                        () => _resolve(
                                          edit,
                                          ConflictResolution.keepMirror,
                                        ),
                                      ),
                              child: const Text('Keep mirror'),
                            ),
                          ],
                        )
                      : null,
                ),
              ),
            const SizedBox(height: 12),
          ],
          Text('Mirrored files',
              style: Theme.of(context).textTheme.titleMedium),
          if (folder == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text('No folder selected yet.'),
            )
          else if (_files.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                  'Mirror is empty. Tap Sync or add files to the source folder.'),
            )
          else
            for (final path in _files)
              ListTile(
                dense: true,
                leading: const Icon(Icons.description_outlined),
                title: Text(path),
                onTap: _busy ? null : () => _run(() => _openFile(path)),
              ),
          if (_editingPath != null) ...<Widget>[
            const Divider(height: 32),
            Text(
              'Edit ${_editingPath!}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _editor,
              maxLines: 10,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: <Widget>[
                FilledButton(
                  onPressed: _busy ? null : () => _run(_save),
                  child: const Text('Save'),
                ),
                TextButton(
                  onPressed:
                      _busy ? null : () => setState(() => _editingPath = null),
                  child: const Text('Close'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
