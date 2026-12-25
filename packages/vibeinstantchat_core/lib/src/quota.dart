/// Daily allowance, counted on the device. See docs/ARCHITECTURE.md for why
/// this is a product limit and not a security boundary.
class Quota {
  Quota({this.day = 0, this.used = 0, this.upgrades = 0});
  static const base = 100, perUpgrade = 100;

  int day, used, upgrades;

  int get limit => base + perUpgrade * upgrades;

  static int _day(DateTime t) =>
      DateTime.utc(t.year, t.month, t.day).millisecondsSinceEpoch ~/ 86400000;

  int remaining(DateTime now) =>
      (limit - (_day(now) > day ? 0 : used)).clamp(0, limit);

  bool take(DateTime now) {
    // Only forward, so winding the clock back gains nothing.
    if (_day(now) > day) {
      day = _day(now);
      used = 0;
    }
    if (used >= limit) return false;
    used++;
    return true;
  }

  Map<String, Object> toJson() =>
      {'day': day, 'used': used, 'upgrades': upgrades};
  factory Quota.fromJson(Map<String, dynamic> j) => Quota(
      day: j['day'] as int,
      used: j['used'] as int,
      upgrades: j['upgrades'] as int);
}
