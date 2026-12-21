/// Numeric IDs come from the local database. Using integer literals avoids
/// SQLite's parameter limit for large libraries. Null leaves the query open.
String bookIdFilter(Set<int>? ids, {String column = 'book_id'}) {
  if (ids == null) return '1';
  if (ids.isEmpty) return '0';
  return '$column IN (${ids.join(',')})';
}
