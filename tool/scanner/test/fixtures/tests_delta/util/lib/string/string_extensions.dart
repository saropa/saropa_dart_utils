extension StringNullExt on String? {
  bool get isNullOrEmpty => this == null || this!.isEmpty;
}
