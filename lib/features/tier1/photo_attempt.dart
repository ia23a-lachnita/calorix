import 'package:uuid/uuid.dart';

/// One consent decision for a particular saved revision, never a reusable grant.
class PhotoAttempt {
  PhotoAttempt._(this.id, this.owner, this.started, this.revision);
  factory PhotoAttempt.create(String owner, DateTime now, int revision) =>
      PhotoAttempt._(const Uuid().v4(), owner, now.toUtc(), revision);

  static const pendingAnonymous = 'pending-first-anonymous-v1';

  PhotoAttempt withOwner(String hash) =>
      PhotoAttempt._(id, hash, started, revision);

  final String id, owner;
  final DateTime started;
  final int revision;

  bool canSend(DateTime now) {
    final age = now.difference(started);
    return !age.isNegative && age < const Duration(minutes: 10);
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'owner': owner,
        'started': started.toIso8601String(),
        'revision': revision,
      };

  factory PhotoAttempt.fromJson(Map<String, dynamic> data) {
    final id = data['id'] as String;
    final owner = data['owner'] as String;
    final revision = data['revision'] as int;
    if (!RegExp(r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$')
            .hasMatch(id) ||
        owner.isEmpty ||
        revision < 1) {
      throw const FormatException('Invalid photo request');
    }
    return PhotoAttempt._(
        id, owner, DateTime.parse(data['started'] as String), revision);
  }
}
