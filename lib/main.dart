import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(NoteTestApp());
}

class NoteTestApp extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NoteTest',
      theme: ThemeData(primarySwatch: Colors.indigo),
      home: NoteListScreen(),
    );
  }
}

enum StorageType { sqlite, file }
enum NoteAction { save, delete }

class Note {
  int? id;
  String title;
  String content;
  DateTime time;

  Note({this.id, required this.title, required this.content, required this.time});

  Map<String, dynamic> toMap() {
    return {'id': id, 'title': title, 'content': content, 'time': time.toIso8601String()};
  }

  factory Note.fromMap(Map<String, dynamic> map) {
    return Note(
      id: map['id'],
      title: map['title'],
      content: map['content'],
      time: DateTime.parse(map['time']),
    );
  }
}

abstract class NoteStorage {
  Future<List<Note>> getNotes(String? query);
  Future<void> addNote(Note note);
  Future<void> updateNote(Note note);
  Future<void> deleteNote(Note note);
}

class SqliteNoteStorage extends NoteStorage {
  Database? _db;

  Future<void> _initDb() async {
    if (_db != null) return;
    String dbPath = path.join(await getDatabasesPath(), 'notetest.db');
    _db = await openDatabase(
      dbPath,
      version: 1,
      onCreate: (db, _) async {
        await db.execute('''CREATE TABLE notes (
          id INTEGER PRIMARY KEY,
          title TEXT,
          content TEXT,
          time TEXT
        )''');
      },
    );
  }

  @override
  Future<List<Note>> getNotes(String? query) async {
    await _initDb();
    String sql = 'SELECT * FROM notes';
    List<dynamic> args = [];
    if (query != null && query.trim().isNotEmpty) {
      sql += ' WHERE title LIKE ? OR content LIKE ? OR time LIKE ?';
      args = ['%$query%', '%$query%', '%$query%'];
    }
    var result = await _db!.rawQuery(sql, args);
    return result.map((m) => Note.fromMap(m)).toList();
  }

  @override
  Future<void> addNote(Note note) async {
    await _initDb();
    note.id = await _db!.insert('notes', note.toMap());
  }

  @override
  Future<void> updateNote(Note note) async {
    await _initDb();
    await _db!.update('notes', note.toMap(), where: 'id = ?', whereArgs: [note.id]);
  }

  @override
  Future<void> deleteNote(Note note) async {
    await _initDb();
    await _db!.delete('notes', where: 'id = ?', whereArgs: [note.id]);
  }
}

class FileNoteStorage extends NoteStorage {
  Future<Directory> _getDir() async {
    final dir = Directory('/storage/emulated/0/Android/media/com.example.note_test/files');
    if (!(await dir.exists())) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<File> _getFile(int id) async {
    final dir = await _getDir();
    return File('${dir.path}/note_$id.txt');
  }

  Future<File> _getIndexFile() async {
    final dir = await _getDir();
    return File('${dir.path}/notes_index.txt');
  }

  Future<List<int>> _getNoteIds() async {
    final indexFile = await _getIndexFile();
    if (!(await indexFile.exists())) return [];
    String content = await indexFile.readAsString();
    if (content.isEmpty) return [];
    return content.split(',').map((e) => int.parse(e)).toList();
  }

  Future<void> _addNoteId(int id) async {
    final list = await _getNoteIds();
    if (!list.contains(id)) {
      list.add(id);
      final indexFile = await _getIndexFile();
      await indexFile.writeAsString(list.join(','));
    }
  }

  Future<void> _removeNoteId(int id) async {
    final list = await _getNoteIds();
    list.remove(id);
    final indexFile = await _getIndexFile();
    await indexFile.writeAsString(list.join(','));
  }

  @override
  Future<List<Note>> getNotes(String? query) async {
    List<int> ids = await _getNoteIds();
    List<Note> notes = [];
    for (var id in ids) {
      final file = await _getFile(id);
      if (await file.exists()) {
        String content = await file.readAsString();
        final lines = content.split('\n');
        if (lines.length >= 3) {
          notes.add(Note(
              id: id,
              title: lines[0],
              content: lines[1],
              time: DateTime.parse(lines[2])));
        }
      }
    }
    if (query != null && query.trim().isNotEmpty) {
      notes = notes
          .where((n) =>
      n.title.contains(query) ||
          n.content.contains(query) ||
          n.time.toString().contains(query))
          .toList();
    }
    notes.sort((a, b) => b.time.compareTo(a.time));
    return notes;
  }

  @override
  Future<void> addNote(Note note) async {
    final ids = await _getNoteIds();
    note.id = DateTime.now().millisecondsSinceEpoch;
    while (ids.contains(note.id)) {
      note.id = note.id! + 1;
    }
    final file = await _getFile(note.id!);
    await file.writeAsString('${note.title}\n${note.content}\n${note.time.toIso8601String()}');
    await _addNoteId(note.id!);
  }

  @override
  Future<void> updateNote(Note note) async {
    if (note.id == null) return;
    final file = await _getFile(note.id!);
    await file.writeAsString('${note.title}\n${note.content}\n${note.time.toIso8601String()}');
  }

  @override
  Future<void> deleteNote(Note note) async {
    if (note.id == null) return;
    final file = await _getFile(note.id!);
    if (await file.exists()) await file.delete();
    await _removeNoteId(note.id!);
  }
}

class NoteListScreen extends StatefulWidget {
  @override
  _NoteListScreenState createState() => _NoteListScreenState();
}

class _NoteListScreenState extends State<NoteListScreen> {
  late NoteStorage _storage;
  List<Note> _notes = [];
  String _searchQuery = '';
  StorageType _storageType = StorageType.sqlite;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _loadStorageType().then((_) => _loadNotes());
  }

  Future<void> _loadStorageType() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    int val = prefs.getInt('storageType') ?? 0;
    _storageType = StorageType.values[val];
    _storage = _storageType == StorageType.sqlite
        ? SqliteNoteStorage()
        : FileNoteStorage();
    setState(() {});
  }

  Future<void> _setStorageType(StorageType type) async {
    if (_storageType == type) return;
    SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt('storageType', type.index);
    _storageType = type;
    _storage = _storageType == StorageType.sqlite
        ? SqliteNoteStorage()
        : FileNoteStorage();
    await _loadNotes();
  }

  Future<void> _loadNotes() async {
    setState(() => _loading = true);
    var notes = await _storage.getNotes(_searchQuery);
    notes.sort((a, b) => b.time.compareTo(a.time));
    setState(() {
      _notes = notes;
      _loading = false;
    });
  }

  void _onSearch(String q) {
    _searchQuery = q;
    _loadNotes();
  }

  Future<void> _editNote(BuildContext context, {Note? note}) async {
    final result = await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => NoteEditScreen(note: note),
      ),
    );

    if (result != null) {
      final action = result['action'] as NoteAction;
      final noteResult = result['note'] as Note?;

      if (action == NoteAction.delete && note != null) {
        await _storage.deleteNote(note);
      } else if (action == NoteAction.save && noteResult != null) {
        if (note == null) {
          await _storage.addNote(noteResult);
        } else {
          await _storage.updateNote(noteResult);
        }
      }

      _loadNotes();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('NoteTest'),
        actions: [
          PopupMenuButton<StorageType>(
            onSelected: _setStorageType,
            itemBuilder: (c) => [
              PopupMenuItem(
                  child: Text('SQLite'),
                  value: StorageType.sqlite),
              PopupMenuItem(
                  child: Text('Local Files'),
                  value: StorageType.file),
            ],
            icon: Icon(Icons.storage),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.all(8.0),
            child: TextField(
              decoration: InputDecoration(
                  hintText: 'Search notes...',
                  fillColor: Colors.white,
                  filled: true,
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder()),
              onChanged: _onSearch,
            ),
          ),
        ),
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator())
          : _notes.isEmpty
          ? Center(child: Text('No notes found'))
          : ListView.builder(
        itemCount: _notes.length,
        itemBuilder: (context, i) {
          final note = _notes[i];
          return Dismissible(
            key: ValueKey(note.id),
            background: Container(color: Colors.red),
            onDismissed: (d) async {
              await _storage.deleteNote(note);
              _loadNotes();
            },
            child: ListTile(
              title: Text(note.title),
              subtitle: Text(note.time.toLocal().toString().substring(0, 16)),
              onTap: () => _editNote(context, note: note),
            ),
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _editNote(context),
        child: Icon(Icons.add),
        tooltip: 'Add note',
      ),
    );
  }
}

class NoteEditScreen extends StatefulWidget {
  final Note? note;
  NoteEditScreen({this.note});
  @override
  _NoteEditScreenState createState() => _NoteEditScreenState();
}

class _NoteEditScreenState extends State<NoteEditScreen> {
  final _formKey = GlobalKey<FormState>();
  late String _title, _content;
  late DateTime _time;

  @override
  void initState() {
    super.initState();
    _title = widget.note?.title ?? '';
    _content = widget.note?.content ?? '';
    _time = widget.note?.time ?? DateTime.now();
  }

  void _save() {
    if (_formKey.currentState!.validate()) {
      _formKey.currentState!.save();
      final noteResult = Note(
          id: widget.note?.id,
          title: _title,
          content: _content,
          time: _time);
      Navigator.of(context).pop({'action': NoteAction.save, 'note': noteResult});
    }
  }

  void _delete() {
    if (widget.note != null) {
      Navigator.of(context).pop({'action': NoteAction.delete, 'note': widget.note});
    }
  }

  Future<void> _pickDateTime() async {
    DateTime? date = await showDatePicker(
      context: context,
      initialDate: _time,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (date == null) return;
    TimeOfDay? time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_time),
    );
    if (time == null) return;
    setState(() {
      _time = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.note == null ? 'New Note' : 'Edit Note'),
        actions: [
          if (widget.note != null)
            IconButton(onPressed: _delete, icon: Icon(Icons.delete)),
          IconButton(onPressed: _save, icon: Icon(Icons.save)),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Form(
          key: _formKey,
          child: Column(
            children: [
              TextFormField(
                initialValue: _title,
                decoration: InputDecoration(labelText: 'Title'),
                onSaved: (v) => _title = v ?? '',
                validator: (v) => v == null || v.isEmpty ? 'Enter title' : null,
              ),
              SizedBox(height: 8),
              TextFormField(
                initialValue: _content,
                decoration: InputDecoration(labelText: 'Content'),
                onSaved: (v) => _content = v ?? '',
                minLines: 2,
                maxLines: 8,
              ),
              SizedBox(height: 8),
              Row(
                children: [
                  Text('Date: ${_time.toLocal().toString().substring(0, 16)}'),
                  Spacer(),
                  TextButton(onPressed: _pickDateTime, child: Text('Change')),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
