import 'local_store_memory.dart'
    if (dart.library.js_interop) 'local_store_web.dart'
    as impl;

/// Small values kept in this browser (localStorage on the web; in memory
/// elsewhere). Failures (private windows, blocked storage) read as null.
String? readLocal(String key) => impl.read(key);

/// Saves [value] under [key], or removes it when null.
void writeLocal(String key, String? value) => impl.write(key, value);
