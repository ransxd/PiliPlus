enum ActionType {
  skip('跳过'),
  mute('静音'),
  full('整个视频'),
  poi('精彩时刻'),
  ;

  final String title;
  const ActionType(this.title);

  static ActionType? safeFromName(String? name) {
    if (name == null) return null;
    for (final value in values) {
      if (value.name == name) return value;
    }
    return null;
  }
}
