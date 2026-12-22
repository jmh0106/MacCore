# 개발 안내

MacCore는 Apple Silicon Mac을 위한 SwiftUI + AppKit 앱입니다. [주요 기능](../README.md)과 [설치 및 사용법](USAGE.md)을 참고하세요.

## 실행과 서명

`MacCore.xcodeproj`를 열고 MacCore / My Mac을 선택합니다. 기본값은 ad-hoc 서명입니다. 빌드와 업데이트 사이에 손쉬운 사용 권한을 유지하려면 `Config/Signing.local.xcconfig`에 유효한 서명 인증서의 `CODE_SIGN_IDENTITY`와 `DEVELOPMENT_TEAM`을 지정하세요. 이 로컬 파일은 Git에서 제외됩니다. 같은 번들 ID와 인증서로 계속 서명해야 권한이 유지됩니다. 현재 설정은 arm64, macOS 14 이상을 대상으로 하며 Xcode 27에서 검증했습니다.

```sh
xcodebuild -project MacCore.xcodeproj -scheme MacCore \
  -configuration Debug -derivedDataPath .build/DerivedData build
```

기존 실행본을 정상 종료한 뒤 새 빌드를 실행하세요. MacCore는 한 번에 한 인스턴스만 실행하며, 다른 경로의 앱을 열어도 기존 실행본이 유지될 수 있습니다. 종료 안내에 임시 캡처가 보이면 먼저 필요한 이미지를 저장하세요.

## 배포

앱의 업데이트는 Sparkle을 사용합니다. `appcast.xml`은 공개 저장소의 main 브랜치에서 제공하며, 새 버전마다 `CFBundleVersion`을 증가시키고 동일한 앱 서명으로 빌드하세요. Sparkle 배포판의 `generate_appcast --account MacCore --download-url-prefix <해당 GitHub Release 다운로드 URL> <업데이트 파일 폴더>`로 서명된 피드를 생성하고 업데이트 파일을 GitHub Release에 올린 뒤 `appcast.xml`을 게시합니다. Sparkle 개인 키는 로그인 키체인에 있으며 안전하게 백업해야 합니다. 키가 없으면 기존 설치본에 새 업데이트를 제공하지 못할 수 있습니다.

바이너리는 소스에 커밋하지 않고 GitHub Releases에 올립니다. 기본 배포 형식은 `MacCore-버전-arm64.dmg`이며 `MacCore.app`과 `/Applications` 바로가기를 넣습니다. 빌드 결과물·DMG·개인 서명 파일은 `.gitignore`에서 제외합니다.

```sh
xcodebuild -project MacCore.xcodeproj -scheme MacCore \
  -configuration Release -derivedDataPath .build/DerivedData build
```

로컬 서명 설정이 있으면 Release도 그 인증서로 서명됩니다. ad-hoc 서명은 빌드마다 코드 식별자가 달라져 손쉬운 사용 권한을 다시 허용해야 할 수 있습니다. 같은 Apple Development 인증서로 서명하면 업데이트 방식과 관계없이 권한 식별자는 유지되지만, Developer ID 공증은 제공하지 않으므로 다른 Mac에서는 첫 실행을 수동 승인해야 할 수 있습니다. 대중에게 매끄럽게 배포하려면 Developer ID 서명과 공증이 필요합니다.

## 코드 구성

| 위치 | 역할 |
| :--- | :--- |
| `MacCore/AppDelegate.swift` | 앱 수명, 메뉴 막대, 설정 창, 단축키 |
| `MacCore/AppModel.swift` | 공유 상태, 기능별 이벤트 연결, 파일 트레이와 알림 |
| `MacCore/TimerStore.swift`, `TimerView.swift` | 독립 타이머, 포모도로 회차 복원, 스톱워치와 시간 표시 |
| `MacCore/ClipboardHistory.swift`, `ClipboardView.swift` | 파일 기반 복사 기록, 검색과 미리보기 |
| `MacCore/Views.swift`, `IslandControls.swift` | 도구 패널, 작은 섬, 알림, 빠른 실행 |
| `MacCore/OverlayController.swift` | 화면 배치, 호버와 드래그 감지 |
| `MacCore/SidebarController.swift` | 창 드래그 감지, 가장자리에서 창 복원 및 포인터 이탈 시 화면 밖으로 이동 |
| `MacCore/QuickControls.swift` | 스크롤 방향, F19 입력기 순환, 시스템 알림 음량 |
| `MacCore/Music.swift`, `SystemMonitor.swift` | 미디어 정보와 시스템 상태 |
| `MacCore/AudioMixerView.swift`, `AudioMixer.swift`, `MixerClients.swift` | 장치 선택, 앱별 출력 감지와 목록 유지, 음량과 출력 경로 관리 |
| `MacCore/AudioHardware.swift`, `MixerIO.h`, `MixerIO.c` | Core Audio 프로세스 탭, 비공개 통합 장치, 실시간 오디오 처리 |
| `MacCore/AIUsage.swift`, `ActivityMonitors.swift` | 구독 한도와 완료·스크린샷·알림 감지 |
| `MacCore/CoreLogic.swift` | 타이머·위치·중복 처리 등의 순수 로직 |

MediaRemoteAdapter는 리비전 `5b6afde3f501a3da567e23bf7f23d562938a1809`에 고정되어 있습니다. 의존성 라이선스는 [ThirdPartyNotices.txt](../MacCore/ThirdPartyNotices.txt)에 정리되어 있습니다.

## 검사

```sh
mkdir -p .build/checks .build/ModuleCache
xcrun swiftc -module-cache-path .build/ModuleCache \
  MacCore/CoreLogic.swift Tests/CoreLogicChecks.swift \
  -o .build/checks/core-checks
.build/checks/core-checks

xcrun swiftc -module-cache-path .build/ModuleCache \
  MacCore/CoreLogic.swift MacCore/TimerStore.swift Tests/TimerStoreChecks.swift \
  -o .build/checks/timer-checks
.build/checks/timer-checks

xcrun clang -c MacCore/MixerIO.c -o .build/checks/MixerIO.o &&
xcrun swiftc -module-cache-path .build/ModuleCache -import-objc-header MacCore/MixerIO.h \
  MacCore/AudioHardware.swift MacCore/MixerClients.swift MacCore/AudioMixer.swift Tests/MixerClientChecks.swift \
  .build/checks/MixerIO.o -o .build/checks/mixer-checks &&
.build/checks/mixer-checks

xcrun swiftc -module-cache-path .build/ModuleCache \
  MacCore/AIUsage.swift Tests/AIUsageChecks.swift \
  -o .build/checks/ai-usage-checks
.build/checks/ai-usage-checks

xcrun swiftc -module-cache-path .build/ModuleCache \
  MacCore/QuickControls.swift Tests/QuickControlChecks.swift \
  -o .build/checks/quick-control-checks
.build/checks/quick-control-checks
```

`quick-control-checks --integration`은 실제 스크롤 방향·알림 음량·입력기·키 매핑을 잠깐 변경한 뒤 복원하는 수동 실행용 검사입니다. F19를 등록한 MacCore 실행본을 먼저 종료해야 합니다. 일반 검사에는 시스템 설정 변경이 없습니다.

### 부하 검사

위의 Release 빌드 후 `bash Tests/run-stress.sh`를 실행합니다. 빌드 산출물 경로를 바꿨다면 `PRODUCTS_DIR`에 Release 디렉터리의 절대 경로를 지정합니다.

오디오 검사는 가상 스테레오 버퍼 10만 개로 증폭·음소거·출력 범위를 검사합니다. 실제 소리를 재생하거나 출력 장치를 바꾸지 않습니다. 앱 검사는 임시 데이터로 시간 설정, 시스템 정보 조회, 믹서 목록 조회, 화면 밖 패널 배치, 클립보드 기록, 앨범 이미지 처리를 반복합니다.

각 행의 CPU 시간은 해당 작업을 모두 수행하는 데 든 밀리초입니다. 최대 RSS는 검사 프로세스가 시작된 뒤 해당 행까지의 누적 최고치입니다. 같은 기기에서 `.build/checks/stress-checks`를 여러 번 실행해 중앙값을 비교하세요. 실제 트랙패드 이벤트와 화면 합성 성능은 실행 중인 앱에서 따로 측정합니다.

추가 검사 파일은 `Tests/DesignChecks.swift`, `Tests/IslandChecks.swift`, `Tests/ClipboardPersistenceChecks.swift`, `Tests/NowPlayingChecks.swift`입니다. SwiftUI 호스트의 콘텐츠 높이, 섬 배치, 복사 기록 저장 실패와 검색, 미디어 상태 전환 등을 다룹니다. AppKit·SwiftUI 및 MediaRemoteAdapter가 필요한 검사는 해당 앱 소스와 패키지를 함께 링크해야 합니다.

## README 이미지

README의 [GIF](assets/)는 MacCore의 SwiftUI 뷰에 예시 데이터를 넣고 노을 배경, 포인터 동작, 화면 전환을 더해 만들었습니다. 음악·앨범 이미지·파일·복사 기록·시스템 수치·AI 한도는 모두 예시입니다. 대시보드와 볼륨 믹서는 설명에 필요한 부분만 보여 줍니다. 사이드 패널은 앱의 등록 안내와 예시로 만든 할 일 목록 창으로 동작을 보여 줍니다.

## AI 완료 신호

MacCore는 아래 로컬 디렉터리의 완료 신호를 확인합니다. 배포된 소스가 외부 도구의 후크를 자동 설치하지는 않습니다. 도구의 완료 후크에서 해당 파일을 쓰도록 연결하거나, 설정에서 macOS 완료 배너 감지를 사용하세요.

```text
~/Library/Application Support/MacCore/AI Completion Signals/
  codex           # 파일 내용: codex
  claude-code     # 파일 내용: claude-code
  antigravity     # 파일 내용: antigravity
```

UTF-8 텍스트로 공급자 이름만 기록하며 작업 내용·대화는 넣지 않습니다. MacCore는 신호를 소비한 뒤 파일을 제거합니다. 앱의 ‘AI 작업 완료’ 설정도 켜져 있어야 합니다.
