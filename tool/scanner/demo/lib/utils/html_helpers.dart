/// Hand-written copy of a saropa_dart_utils member that the hand-written
/// catalog has no rule for: only the library match (libmatch) finds it.
String removeHtmlComments(String html) {
  return html.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
}
