import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/media/media_edit_native.dart';

void main() {
  test(
    'WinRT receives normalized native paths, including mixed separators',
    () {
      expect(
        windowsMediaPath(r'C:\build\walk/../../Atlas4\media/./голос.m4a'),
        r'C:\Atlas4\media\голос.m4a',
      );
      expect(
        windowsMediaPath(r'\\host\share\clips\../note.m4a'),
        r'\\host\share\note.m4a',
      );
      expect(
        windowsMediaPath(r'D:\Медиа 1\файл..2.mp4'),
        r'D:\Медиа 1\файл..2.mp4',
      );
    },
  );
  test('an extended prefix keeps its literal path and NUL is rejected', () {
    const path = r'\\?\C:\Медиа\набор\длинное имя.mp4';
    expect(windowsMediaPath(path), path);
    expect(() => windowsMediaPath('x\u0000.mp4'), throwsArgumentError);
  });
}
