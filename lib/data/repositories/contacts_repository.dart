import '../local/local_store.dart';
import '../models/emergency_contact.dart';

abstract class ContactsRepository {
  /// Sorted by priority (1 first).
  List<EmergencyContact> all();
  void upsert(EmergencyContact contact);
  void delete(String id);
}

class InMemoryContactsRepository implements ContactsRepository {
  final List<EmergencyContact> _contacts = [];

  @override
  List<EmergencyContact> all() {
    final copy = List<EmergencyContact>.from(_contacts)
      ..sort((a, b) => a.priority.compareTo(b.priority));
    return copy;
  }

  @override
  void upsert(EmergencyContact contact) {
    final i = _contacts.indexWhere((c) => c.id == contact.id);
    if (i >= 0) {
      _contacts[i] = contact;
    } else {
      _contacts.add(contact);
    }
  }

  @override
  void delete(String id) => _contacts.removeWhere((c) => c.id == id);
}

class StoredContactsRepository extends InMemoryContactsRepository {
  StoredContactsRepository(this._store) {
    final saved = _store.read(
        _file,
        (j) => [
              for (final c in j as List<dynamic>)
                EmergencyContact.fromJson(c as Map<String, dynamic>),
            ]);
    for (final c in saved ?? const <EmergencyContact>[]) {
      super.upsert(c);
    }
  }

  static const _file = 'contacts.json';
  final LocalStore _store;

  @override
  void upsert(EmergencyContact contact) {
    super.upsert(contact);
    _save();
  }

  @override
  void delete(String id) {
    super.delete(id);
    _save();
  }

  void _save() => _store.write(_file, [for (final c in all()) c.toJson()]);
}
