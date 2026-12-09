final _values = <String, String>{};

String? read(String key) => _values[key];

void write(String key, String? value) {
  if (value == null) {
    _values.remove(key);
  } else {
    _values[key] = value;
  }
}
