import Foundation

enum DCConst {
    static let pkg = "com.dcinside.app.android"
    static let vCode = "100228"
    static let vName = "5.3.44"
    static let signature = "5rJxRKJ2YLHgBgj6RdMZBl2X0KcftUuMoXVug0bsKd0="
    static let userAgent = "dcinside.app"
    static let referer = "http://www.dcinside.com"

    static let fbAppId = "1:477369754343:android:d2ffdd960120a207727842"
    static let fbApiKey = "AIzaSyDcbVof_4Bi2GwJ1H8NjSwSTaMPPZeCE38"
    static let fbProject = "dcinside-b3f40"
    static let fbSender = "477369754343"
    static let fbCert = "43BD70DFC365EC1749F0424D28174DA44EE7659D"
    static let fbInstallationsSdk = "a:18.0.0"
    static let fbClient = "H4sIAAAAAAAA_6tWykhNLCpJSk0sKVayio7VUSpLLSrOzM9TslIyUqoFAFyivEQfAAAA"
    static let fbAppNameHash = "R1dAH9Ui7M-ynoznwBdw01tLxhI"
    static let fbInfo = "g4IHbGFOdmkToOhBO1boBVxFgO7Wuhk"
    static let fbOsVersion = "36"
    static let gmsVersion = "254932038"
    static let fbTargetSdk = "36"
    static let dalvikUA = "Dalvik/2.1.0 (Linux; U; Android 16; SM-S928N Build/BP4A.251205.006)"
    static let gmsUA = "com.google.android.gms/254932038 (Linux; U; Android 16; ko_KR; SM-S928N; Build/BP4A.251205.006; Cronet/144.0.7500.8)"

    static let appHost = "app.dcinside.com"
    static let uploadHost = "upload.dcinside.com"
    static let movieHost = "m4up4.dcinside.com"
    static let mobileHost = "m.dcinside.com"
    static let pcHost = "gall.dcinside.com"
    static let json2Host = "json2.dcinside.com"
    static let signHost = "msign.dcinside.com"

    static let appBase = "https://app.dcinside.com"
    static let uploadBase = "https://upload.dcinside.com"
    static let mobileBase = "https://m.dcinside.com"
    static let json2Base = "https://json2.dcinside.com"
    static let signBase = "https://msign.dcinside.com"

    static let appIdTTL: TimeInterval = 11 * 60 * 60
    static let appIdSettle: TimeInterval = 5.5

    /// 앱이 `redirect.php?hash=`로 감싸는 GET 경로입니다.
    static let redirectedPaths: Set<String> = [
        "/api/gall_list_new.php",
        "/api/gall_view_new.php",
        "/api/comment_new.php",
        "/api/view_img.php"
    ]

    static let appIdHosts: Set<String> = [appHost, uploadHost, mobileHost]
}
