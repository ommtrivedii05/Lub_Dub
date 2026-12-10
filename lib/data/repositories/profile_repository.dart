import '../local/local_store.dart';
import '../models/user_profile.dart';

abstract class ProfileRepository {
  UserProfile load();
  void save(UserProfile profile);
}

class InMemoryProfileRepository implements ProfileRepository {
  UserProfile _profile = const UserProfile();

  @override
  UserProfile load() => _profile;

  @override
  void save(UserProfile profile) => _profile = profile;
}

class StoredProfileRepository implements ProfileRepository {
  StoredProfileRepository(this._store);

  static const _file = 'profile.json';
  final LocalStore _store;
  late UserProfile _profile = _store.read(
          _file, (j) => UserProfile.fromJson(j as Map<String, dynamic>)) ??
      const UserProfile();

  @override
  UserProfile load() => _profile;

  @override
  void save(UserProfile profile) {
    _profile = profile;
    _store.write(_file, profile.toJson());
  }
}
