// swift-tools-version: 5.9

// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import PackageDescription

let package = Package(
  name: "camera_avfoundation",
  platforms: [
    // [LikeZZIX] MediaPipe Tasks 가 iOS 15 이상 (앱 최소 버전 15.5)
    .iOS("15.0")
  ],
  products: [
    .library(
      name: "camera-avfoundation", targets: ["camera_avfoundation"])
  ],
  dependencies: [],
  targets: [
    .target(
      name: "camera_avfoundation",
      // [LikeZZIX] 뷰티용 MediaPipe (Face Landmarker 얼굴 점 + Image Segmenter 피부 영역)
      dependencies: ["MediaPipeTasksVision", "MediaPipeTasksCommonBinary"],
      path: "Sources/camera_avfoundation",
      resources: [
        .process("Resources")
      ],
      // [LikeZZIX] MediaPipe 공식 Package.swift 의 MediaPipeTasksLinker 와 같은 연결 설정
      linkerSettings: [
        .linkedLibrary("c++"),
        .linkedFramework("Accelerate"),
        .linkedFramework("AVFoundation"),
        .linkedFramework("CoreMedia"),
        .linkedFramework("CoreGraphics"),
        .linkedFramework("CoreImage"),
        .linkedFramework("CoreVideo"),
        .linkedFramework("ImageIO"),
        .linkedFramework("Metal"),
        .linkedFramework("QuartzCore"),
        .linkedFramework("UIKit"),
      ]
    ),
    // [LikeZZIX] MediaPipe Tasks 1.4.0 (github.com/google-ai-edge/mediapipe 의 Package.swift 와 같은 파일·체크섬).
    // 저장소 전체(600MB+)를 받지 않도록 바이너리만 직접 가리킨다. 올릴 때는 공식 Package.swift 의 주소·체크섬을 옮긴다.
    .binaryTarget(
      name: "MediaPipeTasksCommonBinary",
      url: "https://dl.google.com/cpdc/20261211-085441/MediaPipeTasksCommon-1.4.0.xcframework.zip",
      checksum: "9f97eae4fbf608692e7d412be9f5143542eedef42cac8a033b581d6a9d1ee9f6"
    ),
    .binaryTarget(
      name: "MediaPipeTasksVision",
      url: "https://dl.google.com/cpdc/20261211-085441/MediaPipeTasksVision-1.4.0.xcframework.zip",
      checksum: "05de3d0dc8fe2ee7493c95562b9e6745e9749cff29dedcb7bd13c0cdbf86e62c"
    ),
  ]
)
