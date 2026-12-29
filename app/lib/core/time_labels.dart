String chatTime(DateTime date) {
  final hour = date.hour % 12;
  return '${hour == 0 ? 12 : hour}:${date.minute.toString().padLeft(2, '0')} ${date.hour < 12 ? 'AM' : 'PM'}';
}
