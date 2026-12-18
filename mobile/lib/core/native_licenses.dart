import 'package:flutter/foundation.dart';

/// Dart 패키지가 아니라서 Flutter 라이선스 화면에 자동으로 나오지 않는 네이티브 라이브러리·모델.
/// 앱 정보 → 오픈소스 라이선스에 함께 보인다.
const nativeLicensePackages = ['MediaPipe'];

const _mediaPipeNotice = '''MediaPipe (Face Landmarker, Image Segmenter, 모델 face_landmarker.task·selfie_multiclass_256x256.tflite)
Copyright 2019-2026 The MediaPipe Authors.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.''';

/// 앱 시작 때 한 번 등록한다.
void registerNativeLicenses() {
  LicenseRegistry.addLicense(() async* {
    yield const LicenseEntryWithLineBreaks(nativeLicensePackages, _mediaPipeNotice);
  });
}
