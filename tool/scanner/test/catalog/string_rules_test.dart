import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:path/path.dart' as p;
import 'package:saropa_scan/saropa_scan.dart';
import 'package:saropa_scan/src/match/lexer.dart';
import 'package:test/test.dart';

/// One fixture per catalog rule in `seeds_string.json`: [pattern] selects the
/// entry (id + pattern), [pos] must produce a finding whose fix is exactly
/// [expected], and [neg] is a near-miss that must NOT trigger that entry.
class _Case {
  const _Case(this.id, this.pattern, this.pos, this.expected, this.neg);
  final String id;
  final String pattern;
  final String pos;
  final String expected;
  final String neg;
}

const List<_Case> _cases = <_Case>[
  _Case(
    r"""string.ensurePrefix""",
    r"""!$1.startsWith($2) ? $2 + $1 : $1""",
    r"""!s.startsWith(t) ? t + s : s""",
    r"""s.ensurePrefix(t)""",
    r"""!s.startsWith(t) ? s + t : s""",
  ),
  _Case(
    r"""string.ensureSuffix""",
    r"""!$1.endsWith($2) ? $1 + $2 : $1""",
    r"""!s.endsWith(t) ? s + t : s""",
    r"""s.ensureSuffix(t)""",
    r"""!s.endsWith(t) ? t + s : s""",
  ),
  _Case(
    r"""string.removePrefix""",
    r"""$1.startsWith($2) ? $1.substring($2.length) : $1""",
    r"""s.startsWith(t) ? s.substring(t.length) : s""",
    r"""s.removePrefix(t)""",
    r"""s.startsWith(t) ? s.substring(t.length) : t""",
  ),
  _Case(
    r"""string.removePrefix""",
    r"""!$1.startsWith($2) ? $1 : $1.substring($2.length)""",
    r"""!s.startsWith(t) ? s : s.substring(t.length)""",
    r"""s.removePrefix(t)""",
    r"""!s.startsWith(t) ? s : s.substring(1)""",
  ),
  _Case(
    r"""string.removeSuffix""",
    r"""$1.endsWith($2) ? $1.substring(0, $1.length - $2.length) : $1""",
    r"""s.endsWith(t) ? s.substring(0, s.length - t.length) : s""",
    r"""s.removeSuffix(t)""",
    r"""s.endsWith(t) ? s.substring(0, s.length - 1) : s""",
  ),
  _Case(
    r"""string.removeSuffix""",
    r"""!$1.endsWith($2) ? $1 : $1.substring(0, $1.length - $2.length)""",
    r"""!s.endsWith(t) ? s : s.substring(0, s.length - t.length)""",
    r"""s.removeSuffix(t)""",
    r"""!s.endsWith(t) ? s : s.substring(0, t.length)""",
  ),
  _Case(
    r"""string.orEmpty""",
    r"""$1 == null ? '' : $1""",
    r"""n == null ? '' : n""",
    r"""n.orEmpty()""",
    r"""n == null ? 'x' : n""",
  ),
  _Case(
    r"""string.orEmpty""",
    r"""$1 != null ? $1 : ''""",
    r"""n != null ? n : ''""",
    r"""n.orEmpty()""",
    r"""n != null ? n : 'x'""",
  ),
  _Case(
    r"""string.nullIfEmpty""",
    r"""$1.isEmpty ? null : $1""",
    r"""s.isEmpty ? null : s""",
    r"""s.nullIfEmpty(trimFirst: false)""",
    r"""s.isEmpty ? null : t""",
  ),
  _Case(
    r"""string.nullIfEmpty""",
    r"""$1.isNotEmpty ? $1 : null""",
    r"""s.isNotEmpty ? s : null""",
    r"""s.nullIfEmpty(trimFirst: false)""",
    r"""s.isNotEmpty ? t : null""",
  ),
  _Case(
    r"""string.nullIfEmpty""",
    r"""$1.trim().isEmpty ? null : $1.trim()""",
    r"""s.trim().isEmpty ? null : s.trim()""",
    r"""s.nullIfEmpty()""",
    r"""s.trim().isEmpty ? null : s""",
  ),
  _Case(
    r"""string.nullIfEmpty""",
    r"""$1.trim().isNotEmpty ? $1.trim() : null""",
    r"""s.trim().isNotEmpty ? s.trim() : null""",
    r"""s.nullIfEmpty()""",
    r"""s.trim().isNotEmpty ? s : null""",
  ),
  _Case(
    r"""string.isWhitespaceOnly""",
    r"""$1.isNotEmpty && $1.trim().isEmpty""",
    r"""s.isNotEmpty && s.trim().isEmpty""",
    r"""s.isWhitespaceOnly""",
    r"""s.isNotEmpty && s.trim().isNotEmpty""",
  ),
  _Case(
    r"""string.isWhitespaceOnly""",
    r"""$1.trim().isEmpty && $1.isNotEmpty""",
    r"""s.trim().isEmpty && s.isNotEmpty""",
    r"""s.isWhitespaceOnly""",
    r"""s.trim().isEmpty && t.isNotEmpty""",
  ),
  _Case(
    r"""string.capitalize""",
    r"""$1.isEmpty ? $1 : $1[0].toUpperCase() + $1.substring(1)""",
    r"""s.isEmpty ? s : s[0].toUpperCase() + s.substring(1)""",
    r"""s.capitalize()""",
    r"""s.isEmpty ? s : t[0].toUpperCase() + s.substring(1)""",
  ),
  _Case(
    r"""string.capitalize""",
    r"""$1.isEmpty ? '' : $1[0].toUpperCase() + $1.substring(1)""",
    r"""s.isEmpty ? '' : s[0].toUpperCase() + s.substring(1)""",
    r"""s.capitalize()""",
    r"""s.isEmpty ? '' : s[0].toLowerCase() + s.substring(1)""",
  ),
  _Case(
    r"""string.capitalize""",
    r"""$1.isNotEmpty ? $1[0].toUpperCase() + $1.substring(1) : $1""",
    r"""s.isNotEmpty ? s[0].toUpperCase() + s.substring(1) : s""",
    r"""s.capitalize()""",
    r"""s.isNotEmpty ? s[0].toUpperCase() + s.substring(2) : s""",
  ),
  _Case(
    r"""string.capitalize""",
    r"""$1.isNotEmpty ? $1[0].toUpperCase() + $1.substring(1) : ''""",
    r"""s.isNotEmpty ? s[0].toUpperCase() + s.substring(1) : ''""",
    r"""s.capitalize()""",
    r"""s.isNotEmpty ? s[1].toUpperCase() + s.substring(1) : ''""",
  ),
  _Case(
    r"""string.capitalize""",
    r"""$1.isEmpty ? $1 : $1.substring(0, 1).toUpperCase() + $1.substring(1)""",
    r"""s.isEmpty ? s : s.substring(0, 1).toUpperCase() + s.substring(1)""",
    r"""s.capitalize()""",
    r"""s.isEmpty ? s : s.substring(0, 2).toUpperCase() + s.substring(1)""",
  ),
  _Case(
    r"""string.capitalize""",
    r"""$1.isEmpty ? '' : $1.substring(0, 1).toUpperCase() + $1.substring(1)""",
    r"""s.isEmpty ? '' : s.substring(0, 1).toUpperCase() + s.substring(1)""",
    r"""s.capitalize()""",
    r"""s.isEmpty ? '' : s.substring(0, 1).toUpperCase() + s.substring(2)""",
  ),
  _Case(
    r"""string.titleCase""",
    r"""$1[0].toUpperCase() + $1.substring(1).toLowerCase()""",
    r"""s[0].toUpperCase() + s.substring(1).toLowerCase()""",
    r"""s.titleCase()""",
    r"""s[0].toUpperCase() + s.substring(1).toUpperCase()""",
  ),
  _Case(
    r"""string.titleCase""",
    r"""$1.substring(0, 1).toUpperCase() + $1.substring(1).toLowerCase()""",
    r"""s.substring(0, 1).toUpperCase() + s.substring(1).toLowerCase()""",
    r"""s.titleCase()""",
    r"""s.substring(0, 1).toUpperCase() + t.substring(1).toLowerCase()""",
  ),
  _Case(
    r"""string.titleCase""",
    r"""$1.isEmpty ? $1 : $1[0].toUpperCase() + $1.substring(1).toLowerCase()""",
    r"""s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase()""",
    r"""s.titleCase()""",
    r"""s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toUpperCase()""",
  ),
  _Case(
    r"""string.titleCase""",
    r"""$1.isEmpty ? '' : $1.substring(0, 1).toUpperCase() + $1.substring(1).toLowerCase()""",
    r"""s.isEmpty ? '' : s.substring(0, 1).toUpperCase() + s.substring(1).toLowerCase()""",
    r"""s.titleCase()""",
    r"""s.isEmpty ? '' : s.substring(0, 1).toLowerCase() + s.substring(1).toLowerCase()""",
  ),
  _Case(
    r"""string.lowerCaseFirstChar""",
    r"""$1[0].toLowerCase() + $1.substring(1)""",
    r"""s[0].toLowerCase() + s.substring(1)""",
    r"""s.lowerCaseFirstChar()""",
    r"""s[0].toLowerCase() + t.substring(1)""",
  ),
  _Case(
    r"""string.lowerCaseFirstChar""",
    r"""$1.substring(0, 1).toLowerCase() + $1.substring(1)""",
    r"""s.substring(0, 1).toLowerCase() + s.substring(1)""",
    r"""s.lowerCaseFirstChar()""",
    r"""s.substring(0, 1).toLowerCase() + s.substring(2)""",
  ),
  _Case(
    r"""string.lowerCaseFirstChar""",
    r"""$1.isEmpty ? $1 : $1[0].toLowerCase() + $1.substring(1)""",
    r"""s.isEmpty ? s : s[0].toLowerCase() + s.substring(1)""",
    r"""s.lowerCaseFirstChar()""",
    r"""s.isEmpty ? t : s[0].toLowerCase() + s.substring(1)""",
  ),
  _Case(
    r"""string.lowerCaseFirstChar""",
    r"""$1.isEmpty ? '' : $1[0].toLowerCase() + $1.substring(1)""",
    r"""s.isEmpty ? '' : s[0].toLowerCase() + s.substring(1)""",
    r"""s.lowerCaseFirstChar()""",
    r"""s.isEmpty ? 'x' : s[0].toLowerCase() + s.substring(1)""",
  ),
  _Case(
    r"""string.capitalizeWords""",
    r"""$1.split(' ').map(($2) => $2.capitalize()).join(' ')""",
    r"""s.split(' ').map((w) => w.capitalize()).join(' ')""",
    r"""s.capitalizeWords()""",
    r"""s.split(' ').map((w) => w.capitalize()).join('-')""",
  ),
  _Case(
    r"""string.capitalizeWords""",
    r"""$1.split(' ').map(($2) => $2.isEmpty ? $2 : $2[0].toUpperCase() + $2.substring(1)).join(' ')""",
    r"""s.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join(' ')""",
    r"""s.capitalizeWords()""",
    r"""s.split(' ').map((w) => w.isEmpty ? w : w[0].toUpperCase() + w.substring(1)).join('_')""",
  ),
  _Case(
    r"""string.capitalizeWords""",
    r"""$1.split(' ').map(($2) => $2.isEmpty ? '' : $2[0].toUpperCase() + $2.substring(1)).join(' ')""",
    r"""s.split(' ').map((w) => w.isEmpty ? '' : w[0].toUpperCase() + w.substring(1)).join(' ')""",
    r"""s.capitalizeWords()""",
    r"""s.split(',').map((w) => w.isEmpty ? '' : w[0].toUpperCase() + w.substring(1)).join(' ')""",
  ),
  _Case(
    r"""string.capitalizeWords""",
    r"""$1.split(' ').map(($2) => $2[0].toUpperCase() + $2.substring(1)).join(' ')""",
    r"""s.split(' ').map((w) => w[0].toUpperCase() + w.substring(1)).join(' ')""",
    r"""s.capitalizeWords()""",
    r"""s.split(' ').map((w) => w[0].toLowerCase() + w.substring(1)).join(' ')""",
  ),
  _Case(
    r"""string.capitalizeWords""",
    r"""$1.split(' ').map(($2) => $2.substring(0, 1).toUpperCase() + $2.substring(1)).join(' ')""",
    r"""s.split(' ').map((w) => w.substring(0, 1).toUpperCase() + w.substring(1)).join(' ')""",
    r"""s.capitalizeWords()""",
    r"""s.split(' ').map((w) => w.substring(0, 1).toUpperCase() + w.substring(2)).join(' ')""",
  ),
  _Case(
    r"""string.swapCase""",
    r"""$1.split('').map(($2) => $2.toUpperCase() == $2 ? $2.toLowerCase() : $2.toUpperCase()).join()""",
    r"""s.split('').map((c) => c.toUpperCase() == c ? c.toLowerCase() : c.toUpperCase()).join()""",
    r"""s.swapCase()""",
    r"""s.split('').map((c) => c.toUpperCase() == c ? c.toLowerCase() : c).join()""",
  ),
  _Case(
    r"""string.isAllLetterUpperCase""",
    r"""RegExp(r'^[A-Z]+$').hasMatch($1)""",
    r"""RegExp(r'^[A-Z]+$').hasMatch(s)""",
    r"""s.isAllLetterUpperCase""",
    r"""RegExp(r'^[a-z]+$').hasMatch(s)""",
  ),
  _Case(
    r"""string.isLatin""",
    r"""RegExp(r'^[a-zA-Z]+$').hasMatch($1)""",
    r"""RegExp(r'^[a-zA-Z]+$').hasMatch(s)""",
    r"""s.isLatin()""",
    r"""RegExp(r'^[a-zA-Z0-9]+$').hasMatch(s)""",
  ),
  _Case(
    r"""string.isLatin""",
    r"""RegExp(r'^[A-Za-z]+$').hasMatch($1)""",
    r"""RegExp(r'^[A-Za-z]+$').hasMatch(s)""",
    r"""s.isLatin()""",
    r"""RegExp(r'^[A-Za-z ]+$').hasMatch(s)""",
  ),
  _Case(
    r"""string.containsIgnoreCase""",
    r"""$1.toLowerCase().indexOf($2.toLowerCase()) != -1""",
    r"""s.toLowerCase().indexOf(t.toLowerCase()) != -1""",
    r"""s.containsIgnoreCase(t)""",
    r"""s.toLowerCase().indexOf(t.toLowerCase()) != 0""",
  ),
  _Case(
    r"""string.containsIgnoreCase""",
    r"""$1.toLowerCase().indexOf($2.toLowerCase()) >= 0""",
    r"""s.toLowerCase().indexOf(t.toLowerCase()) >= 0""",
    r"""s.containsIgnoreCase(t)""",
    r"""s.toLowerCase().indexOf(t.toLowerCase()) >= 1""",
  ),
  _Case(
    r"""string.containsIgnoreCase""",
    r"""$1.toUpperCase().contains($2.toUpperCase())""",
    r"""s.toUpperCase().contains(t.toUpperCase())""",
    r"""s.containsIgnoreCase(t)""",
    r"""s.toUpperCase().contains(t.toLowerCase())""",
  ),
  _Case(
    r"""string.isEquals""",
    r"""$1.toLowerCase() == $2.toLowerCase()""",
    r"""s.toLowerCase() == t.toLowerCase()""",
    r"""s.isEquals(t, normalizeApostrophe: false)""",
    r"""s.toLowerCase() == t.toUpperCase()""",
  ),
  _Case(
    r"""string.isEquals""",
    r"""$1.toUpperCase() == $2.toUpperCase()""",
    r"""s.toUpperCase() == t.toUpperCase()""",
    r"""s.isEquals(t, normalizeApostrophe: false)""",
    r"""s.toUpperCase() == t""",
  ),
  _Case(
    r"""string.isContainsAnyInList""",
    r"""$2.any(($3) => $1.contains($3))""",
    r"""l.any((e) => s.contains(e))""",
    r"""s.isContainsAnyInList(l)""",
    r"""l.any((e) => e.contains(s))""",
  ),
  _Case(
    r"""string.isContainsAnyInList""",
    r"""$2.any(($3) => $1.toLowerCase().contains($3.toLowerCase()))""",
    r"""l.any((e) => s.toLowerCase().contains(e.toLowerCase()))""",
    r"""s.isContainsAnyInList(l, isCaseSensitive: false)""",
    r"""l.any((e) => s.toLowerCase().contains(e))""",
  ),
  _Case(
    r"""string.isStartsWithAny""",
    r"""$2.any(($3) => $1.startsWith($3))""",
    r"""l.any((e) => s.startsWith(e))""",
    r"""s.isStartsWithAny(l)""",
    r"""l.any((e) => e.startsWith(s))""",
  ),
  _Case(
    r"""string.isStartsWithAny""",
    r"""$2.any(($3) => $1.toLowerCase().startsWith($3.toLowerCase()))""",
    r"""l.any((e) => s.toLowerCase().startsWith(e.toLowerCase()))""",
    r"""s.isStartsWithAny(l, isCaseSensitive: false)""",
    r"""l.any((e) => s.toLowerCase().endsWith(e.toLowerCase()))""",
  ),
  _Case(
    r"""string.isEqualsAny""",
    r"""$2.any(($3) => $3 == $1)""",
    r"""l.any((e) => e == s)""",
    r"""s.isEqualsAny(l)""",
    r"""l.any((e) => e != s)""",
  ),
  _Case(
    r"""string.isEqualsAny""",
    r"""$2.any(($3) => $3.toLowerCase() == $1.toLowerCase())""",
    r"""l.any((e) => e.toLowerCase() == s.toLowerCase())""",
    r"""s.isEqualsAny(l, isCaseSensitive: false)""",
    r"""l.any((e) => e.toLowerCase() == s)""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.length > $2 ? $1.substring(0, $2) : $1""",
    r"""s.length > 5 ? s.substring(0, 5) : s""",
    r"""s.substringSafe(0, 5)""",
    r"""s.length > 5 ? s.substring(1, 5) : s""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.length <= $2 ? $1 : $1.substring(0, $2)""",
    r"""s.length <= 5 ? s : s.substring(0, 5)""",
    r"""s.substringSafe(0, 5)""",
    r"""s.length <= 5 ? s : s.substring(1, 5)""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.substring(0, min($1.length, $2))""",
    r"""s.substring(0, min(s.length, 5))""",
    r"""s.substringSafe(0, 5)""",
    r"""s.substring(0, min(t.length, 5))""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.substring(0, math.min($1.length, $2))""",
    r"""s.substring(0, math.min(s.length, 5))""",
    r"""s.substringSafe(0, 5)""",
    r"""s.substring(0, math.min(t.length, 5))""",
  ),
  _Case(
    r"""string.truncateWithEllipsis""",
    r"""$1.length > $2 ? $1.substring(0, $2) + '...' : $1""",
    r"""s.length > 5 ? s.substring(0, 5) + '...' : s""",
    r"""s.truncateWithEllipsis(5)""",
    r"""s.length > 5 ? s.substring(0, 4) + '...' : s""",
  ),
  _Case(
    r"""string.truncateWithEllipsis""",
    r"""$1.length <= $2 ? $1 : $1.substring(0, $2) + '...'""",
    r"""s.length <= 5 ? s : s.substring(0, 5) + '...'""",
    r"""s.truncateWithEllipsis(5)""",
    r"""s.length <= 5 ? s : s.substring(0, 5) + '!'""",
  ),
  _Case(
    r"""string.truncateWithEllipsis""",
    r"""$1.length > $2 ? $1.substring(0, $2) + '…' : $1""",
    r"""s.length > 5 ? s.substring(0, 5) + '…' : s""",
    r"""s.truncateWithEllipsis(5)""",
    r"""s.length > 5 ? s.substring(0, 5) + '...' : t""",
  ),
  _Case(
    r"""string.truncateWithEllipsis""",
    r"""$1.length <= $2 ? $1 : $1.substring(0, $2) + '…'""",
    r"""s.length <= 5 ? s : s.substring(0, 5) + '…'""",
    r"""s.truncateWithEllipsis(5)""",
    r"""s.length >= 5 ? s : s.substring(0, 5) + '…'""",
  ),
  _Case(
    r"""string.removeLastChar""",
    r"""$1.substring(0, $1.length - 1)""",
    r"""s.substring(0, s.length - 1)""",
    r"""s.removeLastChar()""",
    r"""s.substring(0, t.length - 1)""",
  ),
  _Case(
    r"""string.lastChars""",
    r"""$1.substring($1.length - $2)""",
    r"""s.substring(s.length - 3)""",
    r"""s.lastChars(3)""",
    r"""s.substring(t.length - 3)""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.characters.take($2).toString()""",
    r"""s.characters.take(5).toString()""",
    r"""s.substringSafe(0, 5)""",
    r"""s.characters.skip(5).toString()""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.characters.skip($2).toString()""",
    r"""s.characters.skip(2).toString()""",
    r"""s.substringSafe(2)""",
    r"""s.characters.take(2).toString()""",
  ),
  _Case(
    r"""string.lastChars""",
    r"""$1.characters.takeLast($2).toString()""",
    r"""s.characters.takeLast(3).toString()""",
    r"""s.lastChars(3)""",
    r"""s.characters.skipLast(3).toString()""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.characters.take($2).string""",
    r"""s.characters.take(5).string""",
    r"""s.substringSafe(0, 5)""",
    r"""s.characters.skip(5).string""",
  ),
  _Case(
    r"""string.substringSafe""",
    r"""$1.characters.skip($2).string""",
    r"""s.characters.skip(2).string""",
    r"""s.substringSafe(2)""",
    r"""s.characters.take(2).string""",
  ),
  _Case(
    r"""string.lastChars""",
    r"""$1.characters.takeLast($2).string""",
    r"""s.characters.takeLast(3).string""",
    r"""s.lastChars(3)""",
    r"""s.characters.skipLast(3).string""",
  ),
  _Case(
    r"""string.graphemeLength""",
    r"""$1.characters.length""",
    r"""s.characters.length""",
    r"""s.graphemeLength""",
    r"""s.runes.length""",
  ),
  _Case(
    r"""string.secondIndex""",
    r"""$1.indexOf($2, $1.indexOf($2) + 1)""",
    r"""s.indexOf(t, s.indexOf(t) + 1)""",
    r"""s.secondIndex(t)""",
    r"""s.indexOf(t, s.lastIndexOf(t) + 1)""",
  ),
  _Case(
    r"""string.getEverythingBefore""",
    r"""$1.split($2).first""",
    r"""s.split(t).first""",
    r"""s.getEverythingBefore(t)""",
    r"""s.split(t).last""",
  ),
  _Case(
    r"""string.getEverythingAfterLast""",
    r"""$1.split($2).last""",
    r"""s.split(t).last""",
    r"""s.getEverythingAfterLast(t)""",
    r"""s.split(t).length""",
  ),
  _Case(
    r"""string.reversed""",
    r"""String.fromCharCodes($1.runes.toList().reversed)""",
    r"""String.fromCharCodes(s.runes.toList().reversed)""",
    r"""s.reversed""",
    r"""String.fromCharCodes(s.runes.toList())""",
  ),
  _Case(
    r"""string.reversed""",
    r"""String.fromCharCodes($1.runes.toList().reversed.toList())""",
    r"""String.fromCharCodes(s.runes.toList().reversed.toList())""",
    r"""s.reversed""",
    r"""String.fromCharCodes(s.runes.toList().toList())""",
  ),
  _Case(
    r"""string.reversed""",
    r"""$1.split('').reversed.join()""",
    r"""s.split('').reversed.join()""",
    r"""s.reversed""",
    r"""s.split(',').reversed.join()""",
  ),
  _Case(
    r"""string.reversed""",
    r"""$1.split('').reversed.join('')""",
    r"""s.split('').reversed.join('')""",
    r"""s.reversed""",
    r"""s.split(',').reversed.join('')""",
  ),
  _Case(
    r"""string.reversed""",
    r"""String.fromCharCodes($1.codeUnits.reversed)""",
    r"""String.fromCharCodes(s.codeUnits.reversed)""",
    r"""s.reversed""",
    r"""String.fromCharCodes(s.codeUnits.skip(1))""",
  ),
  _Case(
    r"""string.isPalindrome""",
    r"""$1.toLowerCase() == $1.toLowerCase().split('').reversed.join()""",
    r"""s.toLowerCase() == s.toLowerCase().split('').reversed.join()""",
    r"""s.isPalindrome()""",
    r"""s.toLowerCase() == t.toLowerCase().split('').reversed.join()""",
  ),
  _Case(
    r"""string.repeatTimes""",
    r"""List.filled($2, $1).join()""",
    r"""List.filled(3, s).join()""",
    r"""s.repeatTimes(3)""",
    r"""List.filled(3, s).join(',')""",
  ),
  _Case(
    r"""string.repeatTimes""",
    r"""List.filled($2, $1).join('')""",
    r"""List.filled(n, s).join('')""",
    r"""s.repeatTimes(n)""",
    r"""List.filled(n, s).toList()""",
  ),
  _Case(
    r"""string.repeatTimes""",
    r"""List.generate($2, (_) => $1).join()""",
    r"""List.generate(3, (_) => s).join()""",
    r"""s.repeatTimes(3)""",
    r"""List.generate(3, (_) => s).join('-')""",
  ),
  _Case(
    r"""string.repeatTimes""",
    r"""Iterable.generate($2, (_) => $1).join()""",
    r"""Iterable.generate(3, (_) => s).join()""",
    r"""s.repeatTimes(3)""",
    r"""Iterable.generate(3, (_) => s).join(';')""",
  ),
  _Case(
    r"""string.isNumber""",
    r"""int.tryParse($1) == null""",
    r"""int.tryParse(s) == null""",
    r"""!s.isNumber""",
    r"""double.tryParse(s) == null""",
  ),
  _Case(
    r"""string.isNumeric""",
    r"""double.tryParse($1) == null""",
    r"""double.tryParse(s) == null""",
    r"""!s.isNumeric()""",
    r"""int.tryParse(s) != null""",
  ),
  _Case(
    r"""string.toIntNullable""",
    r"""$1.isEmpty ? null : int.tryParse($1)""",
    r"""s.isEmpty ? null : int.tryParse(s)""",
    r"""s.toIntNullable()""",
    r"""s.isEmpty ? null : int.tryParse(t)""",
  ),
  _Case(
    r"""string.toIntNullable""",
    r"""$1.isNotEmpty ? int.tryParse($1) : null""",
    r"""s.isNotEmpty ? int.tryParse(s) : null""",
    r"""s.toIntNullable()""",
    r"""s.isNotEmpty ? int.tryParse(s) : 0""",
  ),
  _Case(
    r"""string.toDoubleNullable""",
    r"""$1.isEmpty ? null : double.tryParse($1)""",
    r"""s.isEmpty ? null : double.tryParse(s)""",
    r"""s.toDoubleNullable()""",
    r"""s.isEmpty ? null : double.tryParse(t)""",
  ),
  _Case(
    r"""string.toDoubleNullable""",
    r"""$1.isNotEmpty ? double.tryParse($1) : null""",
    r"""s.isNotEmpty ? double.tryParse(s) : null""",
    r"""s.toDoubleNullable()""",
    r"""s.isNotEmpty ? double.tryParse(s) : 0""",
  ),
  _Case(
    r"""string.hasAnyDigits""",
    r"""$1.contains(RegExp(r'\d'))""",
    r"""s.contains(RegExp(r'\d'))""",
    r"""s.hasAnyDigits()""",
    r"""s.contains(RegExp(r'\D'))""",
  ),
  _Case(
    r"""string.hasAnyDigits""",
    r"""$1.contains(RegExp(r'[0-9]'))""",
    r"""s.contains(RegExp(r'[0-9]'))""",
    r"""s.hasAnyDigits()""",
    r"""s.contains(RegExp(r'[0-8]'))""",
  ),
  _Case(
    r"""string.hasAnyDigits""",
    r"""RegExp(r'\d').hasMatch($1)""",
    r"""RegExp(r'\d').hasMatch(s)""",
    r"""s.hasAnyDigits()""",
    r"""RegExp(r'\d+$').hasMatch(s)""",
  ),
  _Case(
    r"""string.removeNonNumbers""",
    r"""$1.replaceAll(RegExp(r'\D'), '')""",
    r"""s.replaceAll(RegExp(r'\D'), '')""",
    r"""s.removeNonNumbers()""",
    r"""s.replaceAll(RegExp(r'\D'), '-')""",
  ),
  _Case(
    r"""string.removeNonNumbers""",
    r"""$1.replaceAll(RegExp(r'[^0-9]'), '')""",
    r"""s.replaceAll(RegExp(r'[^0-9]'), '')""",
    r"""s.removeNonNumbers()""",
    r"""s.replaceAll(RegExp(r'[^0-9]'), '-')""",
  ),
  _Case(
    r"""string.removeNonNumbers""",
    r"""$1.replaceAll(RegExp(r'[^\d]'), '')""",
    r"""s.replaceAll(RegExp(r'[^\d]'), '')""",
    r"""s.removeNonNumbers()""",
    r"""s.replaceAll(RegExp(r'[^\d]'), '-')""",
  ),
  _Case(
    r"""string.removeNonAlphaNumeric""",
    r"""$1.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')""",
    r"""s.replaceAll(RegExp(r'[^A-Za-z0-9]'), '')""",
    r"""s.removeNonAlphaNumeric()""",
    r"""s.replaceAll(RegExp(r'[^A-Za-z0-9]'), ' ')""",
  ),
  _Case(
    r"""string.removeNonAlphaNumeric""",
    r"""$1.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')""",
    r"""s.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '')""",
    r"""s.removeNonAlphaNumeric()""",
    r"""s.replaceAll(RegExp(r'[^a-zA-Z0-9]'), ' ')""",
  ),
  _Case(
    r"""string.toAlphaOnly""",
    r"""$1.replaceAll(RegExp(r'[^A-Za-z]'), '')""",
    r"""s.replaceAll(RegExp(r'[^A-Za-z]'), '')""",
    r"""s.toAlphaOnly()""",
    r"""s.replaceAll(RegExp(r'[^A-Za-z]'), '_')""",
  ),
  _Case(
    r"""string.toAlphaOnly""",
    r"""$1.replaceAll(RegExp(r'[^a-zA-Z]'), '')""",
    r"""s.replaceAll(RegExp(r'[^a-zA-Z]'), '')""",
    r"""s.toAlphaOnly()""",
    r"""s.replaceAll(RegExp(r'[^a-zA-Z]'), '_')""",
  ),
  _Case(
    r"""string.removePunctuation""",
    r"""$1.replaceAll(RegExp(r'[^\p{L}\s\p{N}]+', unicode: true), '')""",
    r"""s.replaceAll(RegExp(r'[^\p{L}\s\p{N}]+', unicode: true), '')""",
    r"""s.removePunctuation()""",
    r"""s.replaceAll(RegExp(r'[^\p{L}\s]+', unicode: true), '')""",
  ),
  _Case(
    r"""string.compressSpaces""",
    r"""$1.replaceAll(RegExp(r'\s+'), ' ').trim()""",
    r"""s.replaceAll(RegExp(r'\s+'), ' ').trim()""",
    r"""s.compressSpaces()""",
    r"""s.replaceAll(RegExp(r'\s+'), '').trim()""",
  ),
  _Case(
    r"""string.compressSpaces""",
    r"""$1.trim().replaceAll(RegExp(r'\s+'), ' ')""",
    r"""s.trim().replaceAll(RegExp(r'\s+'), ' ')""",
    r"""s.compressSpaces()""",
    r"""s.trim().replaceAll(RegExp(r'\s+'), '')""",
  ),
  _Case(
    r"""string.wordCount""",
    r"""$1.trim().isEmpty ? 0 : $1.trim().split(RegExp(r'\s+')).length""",
    r"""s.trim().isEmpty ? 0 : s.trim().split(RegExp(r'\s+')).length""",
    r"""s.wordCount()""",
    r"""s.trim().isEmpty ? 0 : s.trim().split(RegExp(r',')).length""",
  ),
  _Case(
    r"""string.wordCount""",
    r"""$1.split(RegExp(r'\s+')).where(($2) => $2.isNotEmpty).length""",
    r"""s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length""",
    r"""s.wordCount()""",
    r"""s.split(RegExp(r'\s+')).where((w) => w.isEmpty).length""",
  ),
  _Case(
    r"""string.wordCount""",
    r"""$1.trim().split(RegExp(r'\s+')).length""",
    r"""s.trim().split(RegExp(r'\s+')).length""",
    r"""s.wordCount()""",
    r"""s.trim().split(RegExp(r'\s+')).first""",
  ),
  _Case(
    r"""string.reverseWords""",
    r"""$1.split(' ').reversed.join(' ')""",
    r"""s.split(' ').reversed.join(' ')""",
    r"""s.reverseWords()""",
    r"""s.split(' ').reversed.join('-')""",
  ),
  _Case(
    r"""string.trimLines""",
    r"""$1.split('\n').map(($2) => $2.trim()).where(($3) => $3.isNotEmpty).join('\n')""",
    r"""s.split('\n').map((l) => l.trim()).where((x) => x.isNotEmpty).join('\n')""",
    r"""s.trimLines()""",
    r"""s.split('\n').map((l) => l.trim()).where((x) => x.isNotEmpty).join(' ')""",
  ),
  _Case(
    r"""string.joinLines""",
    r"""$1.split('\n').join($A)""",
    r"""s.split('\n').join(', ')""",
    r"""s.joinLines(', ')""",
    r"""s.split('\r\n').join(', ')""",
  ),
  _Case(
    r"""string.joinLines""",
    r"""$1.split('\n').join()""",
    r"""s.split('\n').join()""",
    r"""s.joinLines('')""",
    r"""s.split(',').join()""",
  ),
  _Case(
    r"""string.splitIntoLines""",
    r"""$1.split(RegExp(r'\r\n|\r|\n'))""",
    r"""s.split(RegExp(r'\r\n|\r|\n'))""",
    r"""s.splitIntoLines()""",
    r"""s.split(RegExp(r'\r\n|\r'))""",
  ),
  _Case(
    r"""string.splitIntoLines""",
    r"""$1.split(RegExp(r'\r?\n'))""",
    r"""s.split(RegExp(r'\r?\n'))""",
    r"""s.splitIntoLines()""",
    r"""s.split(RegExp(r'\r?\t'))""",
  ),
  _Case(
    r"""string.normalizeLineBreaks""",
    r"""$1.replaceAll('\r\n', '\n').replaceAll('\r', '\n')""",
    r"""s.replaceAll('\r\n', '\n').replaceAll('\r', '\n')""",
    r"""s.normalizeLineBreaks()""",
    r"""s.replaceAll('\r\n', '\n').replaceAll('\n', '\r')""",
  ),
  _Case(
    r"""string.normalizeLineBreaks""",
    r"""$1.replaceAll(RegExp(r'\r\n|\r|\n'), '\n')""",
    r"""s.replaceAll(RegExp(r'\r\n|\r|\n'), '\n')""",
    r"""s.normalizeLineBreaks()""",
    r"""s.replaceAll(RegExp(r'\r\n|\r|\n'), ' ')""",
  ),
  _Case(
    r"""string.normalizeLineBreaks""",
    r"""$1.replaceAll(RegExp(r'\r\n?'), '\n')""",
    r"""s.replaceAll(RegExp(r'\r\n?'), '\n')""",
    r"""s.normalizeLineBreaks()""",
    r"""s.replaceAll(RegExp(r'\n\r?'), '\n')""",
  ),
  _Case(
    r"""string.stripBom""",
    r"""$1.startsWith('\uFEFF') ? $1.substring(1) : $1""",
    r"""s.startsWith('\uFEFF') ? s.substring(1) : s""",
    r"""s.stripBom()""",
    r"""s.startsWith('\uFEFF') ? s.substring(2) : s""",
  ),
  _Case(
    r"""string.firstCharacter""",
    r"""$1.isEmpty ? '' : $1[0]""",
    r"""s.isEmpty ? '' : s[0]""",
    r"""s.firstCharacter(trim: false, supportGraphemes: false)""",
    r"""s.isEmpty ? '' : s[1]""",
  ),
];

String _wrap(String expr) =>
    'Object? f(String s, String t, String? n, int k, List<String> l) => $expr;';

int _offset(String src, int line, int col) {
  var off = 0;
  for (var i = 1; i < line; i++) {
    off = src.indexOf('\n', off) + 1;
  }
  return off + col - 1;
}

/// Applies the fix edits (single-file, non-overlapping) to [src].
String _apply(String src, Fix fix) {
  final edits = [...fix.edits]..sort(
      (a, b) => _offset(
        src,
        b.range.startLine,
        b.range.startCol,
      ).compareTo(_offset(src, a.range.startLine, a.range.startCol)),
    );
  var out = src;
  for (final e in edits) {
    out = out.replaceRange(
      _offset(src, e.range.startLine, e.range.startCol),
      _offset(src, e.range.endLine, e.range.endCol),
      e.newText,
    );
  }
  return out;
}

/// Finds the repo `lib/` dir (when the scanner is in tool/scanner of the util repo).
Directory? _utilsLib() {
  final env = Platform.environment['SAROPA_UTILS_LIB'];
  if (env != null && Directory(env).existsSync()) return Directory(env);
  var d = Directory.current.absolute;
  for (var i = 0; i < 6; i++) {
    final lib = Directory(p.join(d.path, 'lib', 'string'));
    if (lib.existsSync() &&
        File(p.join(d.path, 'pubspec.yaml'))
            .readAsStringSync()
            .contains('name: saropa_dart_utils')) {
      return Directory(p.join(d.path, 'lib'));
    }
    d = d.parent;
  }
  return null;
}

void main() {
  late List<CatalogEntry> entries;
  late List<Map<String, dynamic>> raw;

  setUpAll(() async {
    final dir = await defaultCatalogDir();
    final file = File(p.join(dir.path, 'seeds_string.json'));
    raw = ((jsonDecode(file.readAsStringSync())
            as Map<String, dynamic>)['entries'] as List<dynamic>)
        .cast<Map<String, dynamic>>();
    entries = raw.map(CatalogEntry.fromJson).toList();
  });

  /// Matcher holding only the one entry under test, so overlapping seeds cannot mask it.
  CatalogMatcher only(String id, String pattern) =>
      CatalogMatcher(entries.where((e) => e.id == id && e.pattern == pattern));

  test('every rule has exactly one fixture and valid metadata', () {
    expect(entries.length, greaterThanOrEqualTo(60));
    expect(_cases.length, entries.length);
    final keys = entries.map((e) => '${e.id}|${e.pattern}').toSet();
    expect(keys.length, entries.length, reason: 'duplicate id+pattern');
    expect(_cases.map((c) => '${c.id}|${c.pattern}').toSet(), keys);
    for (final e in entries) {
      expect(e.matcher, 'tokens', reason: e.id);
      expect(e.safety, anyOf('safe', 'review'), reason: e.id);
      expect(
        e.confidence,
        inInclusiveRange(0.4, 1.0),
        reason: e.id,
      ); // 0.4-0.49: type-ambiguous (needsResolve) rules
      expect(e.message, isNotEmpty, reason: e.id);
      expect(e.replacement, isNotNull, reason: e.id);
      expect(
        e.import,
        startsWith('package:saropa_dart_utils/string/'),
        reason: e.id,
      );
      if (e.safety == 'safe')
        expect(e.confidence, greaterThanOrEqualTo(0.7), reason: e.id);
    }
  });

  test('util names and imports exist in lib/', () {
    final lib = _utilsLib();
    if (lib == null) {
      markTestSkipped(
        'saropa_dart_utils lib/ not found (set SAROPA_UTILS_LIB)',
      );
      return;
    }
    for (final e in entries) {
      final file = File(
        p.join(
          lib.path,
          e.import.substring('package:saropa_dart_utils/'.length),
        ),
      );
      expect(file.existsSync(), isTrue, reason: '${e.id}: ${e.import}');
      final src = file.readAsStringSync();
      final parts = e.util.split('.');
      expect(
        RegExp('extension\\s+${parts[0]}\\b').hasMatch(src),
        isTrue,
        reason: '${e.id}: ${e.util}',
      );
      expect(
        RegExp('\\b${parts[1]}\\b').hasMatch(src),
        isTrue,
        reason: '${e.id}: ${e.util}',
      );
    }
  });

  // BUG-039: `a?.name.isEquals(x)` is a bool? where the manual form was a
  // bool, so a null-aware operand on either side must veto the rule.
  test('string.isEquals is not offered for a null-aware operand', () {
    for (final pattern in <String>[
      r'$1.toLowerCase() == $2.toLowerCase()',
      r'$1.toUpperCase() == $2.toUpperCase()',
    ]) {
      final m = only('string.isEquals', pattern);
      final op = pattern.contains('Lower') ? 'toLowerCase' : 'toUpperCase';
      expect(
        m.scanSource(_wrap('n?.trim().$op() == s.$op()'), 'lib/t.dart'),
        isEmpty,
        reason: pattern,
      );
      expect(
        m.scanSource(_wrap('s.$op() == n?.trim().$op()'), 'lib/t.dart'),
        isEmpty,
        reason: pattern,
      );
    }
  });

  // BUG-039: an empty input gives an unmodifiable list from the util, so the
  // rewrite must not be applied without review.
  test('string.splitIntoLines is a review fix', () {
    final m = only('string.splitIntoLines', r"$1.split(RegExp(r'\r\n|\r|\n'))");
    final found = m.scanSource(
      _wrap(r"s.split(RegExp(r'\r\n|\r|\n'))"),
      'lib/t.dart',
    );
    expect(found.single.fix?.safety, 'review');
  });

  // BUG-047: `list.any((e) => set.contains(e))` is exact membership, not a
  // substring search. The token matcher cannot see types, so the rule vetoes
  // a receiver whose same-file declaration is a Set/List; a String receiver
  // (even one reached through a List loop variable) must still be reported.
  group('string.isContainsAnyInList receiver declaration (BUG-047)', () {
    const patterns = <String, String>{
      r'$2.any(($3) => $1.contains($3))': 'contains(',
      r'$2.any(($3) => $1.toLowerCase().contains($3.toLowerCase()))':
          'toLowerCase().contains(',
    };
    // Builds the source with the receiver call shaped for each variant.
    String call(String recv, String variant) => variant == 'contains('
        ? '$recv.contains(e)'
        : '$recv.toLowerCase().contains(e.toLowerCase())';
    int count(String pattern, String src) =>
        only('string.isContainsAnyInList', pattern)
            .scanSource(src, 'lib/t.dart')
            .where((f) => f.ruleId == 'string.isContainsAnyInList')
            .length;

    for (final e in patterns.entries) {
      test('String receiver is still reported: ${e.value}', () {
        final src = 'bool a(String s, List<String> l) => '
            'l.any((String e) => ${call('s', e.value)});';
        expect(count(e.key, src), 1);
      });
      test('Set receiver declared in file is not reported: ${e.value}', () {
        final src = "const Set<String> words = <String>{'a'};\n"
            'bool b(List<String> parts) => '
            'parts.any((String e) => ${call('words', e.value)});';
        expect(count(e.key, src), 0);
      });
      test('List parameter receiver is not reported: ${e.value}', () {
        final src = 'bool c(List<String> w, List<String> p) => '
            'p.any((String e) => ${call('w', e.value)});';
        expect(count(e.key, src), 0);
      });
      test('collection literal initialiser is not reported: ${e.value}', () {
        final src = "final words = <String>{'a'};\n"
            'bool d(List<String> p) => '
            'p.any((String e) => ${call('words', e.value)});';
        expect(count(e.key, src), 0);
      });
      test('a name also declared as String stays reported: ${e.value}', () {
        final src = 'bool f(String w, List<String> p) => '
            'p.any((String e) => ${call('w', e.value)});\n'
            'bool g(List<String> w) => w.isEmpty;';
        expect(count(e.key, src), 1);
      });
      // Same name is a Set in one scope but a String via `final text = ...`
      // in another: the String declaration must cancel the veto.
      test('inferred String in another scope stays reported: ${e.value}', () {
        final src = "final text = <String>{'a'};\n"
            'bool h(Person p, List<String> l) {\n'
            '  final text = p.name;\n'
            '  return l.any((String e) => ${call('text', e.value)});\n'
            '}';
        expect(count(e.key, src), 1);
      });
      // `obj.title = {...}` is a field assignment, not a declaration of `title`.
      test('field assignment of a literal does not suppress: ${e.value}', () {
        final src = 'bool i(Obj obj, String title, List<String> l) {\n'
            '  obj.title = {};\n'
            '  return l.any((String e) => ${call('title', e.value)});\n'
            '}';
        expect(count(e.key, src), 1);
      });
      test('untyped field assignment alone does not suppress: ${e.value}', () {
        final src = 'bool j(Obj obj, dynamic title, List<String> l) {\n'
            '  obj.title = [1];\n'
            '  return l.any((e) => ${call('title', e.value)});\n'
            '}';
        expect(count(e.key, src), 1);
      });
      test('record type argument Set is not reported: ${e.value}', () {
        final src = 'bool k(Set<(String, int)> pairs, List<String> p) => '
            'p.any((String e) => ${call('pairs', e.value)});';
        expect(count(e.key, src), 0);
      });
      test('nested generic Set is not reported: ${e.value}', () {
        final src = 'bool m(Set<Foo<Bar, Baz>> items, List<String> p) => '
            'p.any((String e) => ${call('items', e.value)});';
        expect(count(e.key, src), 0);
      });
      test('function type argument Set is not reported: ${e.value}', () {
        final src = 'bool n(Set<void Function()> cbs, List<String> p) => '
            'p.any((String e) => ${call('cbs', e.value)});';
        expect(count(e.key, src), 0);
      });
      test('second-parameter List (after a comma) is not reported: ${e.value}',
          () {
        final src = 'bool o(String x, List<String> w, List<String> p) => '
            'p.any((String e) => ${call('w', e.value)});';
        expect(count(e.key, src), 0);
      });
      // The matcher captures `this.words` as the bare name `words`, so the
      // field declaration vetoes it.
      test('this.words receiver is vetoed by the field: ${e.value}', () {
        final src = 'class C {\n'
            '  final Set<String> words = {};\n'
            '  bool q(List<String> p) => '
            'p.any((String e) => ${call('this.words', e.value)});\n'
            '}';
        expect(count(e.key, src), 0);
      });
      // Documented limit: only bare identifiers are checked; `obj.words`
      // stays reported.
      test('obj.words receiver stays reported: ${e.value}', () {
        final src = 'class C {\n'
            '  final Set<String> words = {};\n'
            '  bool q(C obj, List<String> p) => '
            'p.any((String e) => ${call('obj.words', e.value)});\n'
            '}';
        expect(count(e.key, src), 1);
      });
    }
    // Declaration-shaped text inside comments or string literals must neither
    // veto a real String finding nor be needed for a real declaration to work.
    for (final e in patterns.entries) {
      // A String receiver `w` used by the rule; `fake` is the decoy text.
      String strSrc(String fake) => '$fake\n'
          'bool a(Foo w, List<String> l) => '
          'l.any((String e) => ${call('w', e.value)});';
      const fakes = <String, String>{
        'line comment': '// Set<String> w;',
        'block comment': '/* final Set<String> w = {}; */',
        'doc comment': '/// Set<String> w = <String>{};',
        'string literal': "const s1 = 'Set<String> w';",
        'raw string': "const s2 = r'final w = <String>{}';",
        'triple-quoted multi-line string':
            "const s3 = '''\nSet<String> w;\n''';",
      };
      for (final f in fakes.entries) {
        test('decoy in ${f.key} does not suppress: ${e.value}', () {
          expect(count(e.key, strSrc(f.value)), 1);
        });
      }
      test('real declaration beside decoys still suppresses: ${e.value}', () {
        final src = '// String w;\n'
            "const d = 'String w';\n"
            '/* dynamic w */\n'
            'bool a(Set<String> w, List<String> l) => '
            'l.any((String e) => ${call('w', e.value)});';
        expect(count(e.key, src), 0);
      });
      // Decoy text sitting after an interpolation in the same literal: the
      // literal pieces are blanked, so it must not fake a declaration.
      test('decoy in an interpolated string does not suppress: ${e.value}', () {
        final src = "const s = 'a \${1} Set<String> w \$x';\n"
            'bool a(Foo w, List<String> l) => '
            'l.any((String e) => ${call('w', e.value)});';
        expect(count(e.key, src), 1);
      });
      // A string-literal decoy is the ONLY thing that would veto here, so this
      // fails if string blanking ever stops working.
      test('string-only decoy guards string blanking: ${e.value}', () {
        final src = "const s = 'final Set<String> w = {};';\n"
            'bool a(Foo w, List<String> l) => '
            'l.any((String e) => ${call('w', e.value)});';
        expect(count(e.key, src), 1);
      });
    }

    group('blankCommentsAndStrings', () {
      test('keeps interpolated code and blanks only literal text', () {
        const src = "var a = 'hi \${w.x} there \$w end';";
        final out = blankCommentsAndStrings(src);
        expect(out.length, src.length);
        expect(out, contains('\${w.x}'));
        expect(out, contains('\$w'));
        expect(out, isNot(contains('hi')));
        expect(out, isNot(contains('there')));
        expect(out, isNot(contains('end')));
      });
    });

    // The lexer cannot be made to fail on demand (non-ASCII identifiers lex
    // fine), so the fallback stripper is exercised directly. Its output is then
    // fed to the real check: a decoy must not hide a real String receiver.
    group('blankCommentsAndStringsFallback', () {
      const decoys = <String>[
        '// Set<String> w;',
        '/// Set<String> w;',
        '/* final Set<String> w = {}; */',
        "const a = 'Set<String> w';",
        'const a = "Set<String> w";',
        "const a = r'Set<String> w';",
        "const a = '''\nSet<String> w;\n''';",
        "const a = r'''\nSet<String> w;\n''';",
        "const a = 'it\\'s Set<String> w';",
      ];
      for (final d in decoys) {
        test('blanks decoy and keeps layout: ${d.replaceAll('\n', ' ')}', () {
          final out = blankCommentsAndStringsFallback(d);
          expect(out.length, d.length);
          expect(out, isNot(contains('Set<String>')));
          expect('\n'.allMatches(out).length, '\n'.allMatches(d).length);
        });
        test('decoy plus real String receiver is still reported: $d', () {
          final real = 'bool a(String w, List<String> l) => '
              'l.any((String e) => w.contains(e));';
          final src = blankCommentsAndStringsFallback('$d\n$real');
          expect(
            count(r'$2.any(($3) => $1.contains($3))', src),
            1,
          );
        });
      }
      test('a // inside a string does not start a comment', () {
        const src = "var u = 'http://x'; String w = 'k';";
        expect(blankCommentsAndStringsFallback(src), contains('String w'));
      });
      test('an apostrophe inside a comment does not start a string', () {
        const src = "// it's\nString w = 'k';";
        expect(blankCommentsAndStringsFallback(src), contains('String w'));
      });
    });
  });

  for (final c in _cases) {
    group('${c.id}  ${c.pattern}', () {
      test('positive: matches and fix parses', () {
        final src = _wrap(c.pos);
        final found = only(
          c.id,
          c.pattern,
        ).scanSource(src, 'lib/t.dart').where((f) => f.ruleId == c.id).toList();
        expect(found, hasLength(1), reason: c.pos);
        final f = found.single;
        expect(f.fix, isNotNull);
        expect(f.fix!.edits, hasLength(1));
        expect(f.fix!.edits.single.newText, c.expected);
        expect(f.fix!.addImports, hasLength(1));
        final fixed = _apply(src, f.fix!);
        expect(fixed, _wrap(c.expected));
        final parsed = parseString(content: fixed, throwIfDiagnostics: false);
        expect(parsed.errors, isEmpty, reason: fixed);
      });

      test('negative: near miss does not match', () {
        final found = only(
          c.id,
          c.pattern,
        ).scanSource(_wrap(c.neg), 'lib/t.dart');
        expect(found, isEmpty, reason: c.neg);
      });
    });
  }
}
