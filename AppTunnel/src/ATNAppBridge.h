#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 터널 상태(시작·중지·프로필 전환)가 바뀔 때 메인 큐에서 발행되는 알림
FOUNDATION_EXPORT NSNotificationName const ATNTunnelStateDidChangeNotification;

#ifdef __cplusplus
extern "C" {
#endif

/// DCApp 설정 화면에서 바로 push / sheet로 띄울 수 있는 AppTunnel 설정 ViewController 생성
UIViewController *ATNMakeSettingsViewController(void);

/// 지정한 presenter(nil이면 현재 키 윈도우 최상단 VC) 위에 AppTunnel 설정 모달 표시
void ATNPresentSettingsFromVC(UIViewController * _Nullable presenter);

/// 현재 선택된(또는 기본) 프로필에 WireGuard 설정 또는 프록시 서버가 저장되어 있는지 여부
BOOL ATNHasConfiguredProfile(void);

/// 현재 AppTunnel 터널/프록시가 실행 중인지 여부
BOOL ATNIsTunnelRunning(void);

/// 실행 중인 로컬 무인증 프록시 포트 (WKWebView용 webkitPort 우선, 없으면 메인 로컬 포트, 미실행 시 0)
uint16_t ATNCurrentProxyPort(void);

/// 앱 재시작 없이 현재 저장된 프로필로 즉시 터널 시작 (성공 시 YES, 실패 시 errorOut 채움)
BOOL ATNStartRuntimeTunnel(NSString * _Nullable * _Nullable errorOut);

/// 앱 재시작 없이 실행 중인 터널 즉시 중지
void ATNStopRuntimeTunnel(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
