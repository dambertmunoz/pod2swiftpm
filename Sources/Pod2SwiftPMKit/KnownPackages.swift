import Foundation

/// Popular pods whose authors publish an official Swift package with the same version tags.
/// `migrate` references these packages instead of converting the pods (only for pods from a
/// spec repo; a :path or :git pod may be a fork). Product names were checked against each
/// repository's Package.swift. A `--map` entry always wins; `--no-known-packages` turns this off.
enum KnownPackages {
    struct Entry: Equatable {
        let url: String
        let product: String
    }

    private static let firebase = "https://github.com/firebase/firebase-ios-sdk.git"
    private static let gul = "https://github.com/google/GoogleUtilities.git"

    /// Pod or subspec name -> package and product. A subspec without its own entry uses its pod's.
    static let entries: [String: Entry] = {
        var e: [String: Entry] = [:]
        func add(_ url: String, _ pairs: [(String, String)]) {
            for (pod, product) in pairs { e[pod] = Entry(url: url, product: product) }
        }
        add(firebase, [
            ("Firebase/CoreOnly", "FirebaseCore"), ("Firebase/Core", "FirebaseAnalytics"),
            ("Firebase/Analytics", "FirebaseAnalytics"), ("Firebase/Auth", "FirebaseAuth"),
            ("Firebase/AppCheck", "FirebaseAppCheck"), ("Firebase/AppDistribution", "FirebaseAppDistribution-Beta"),
            ("Firebase/Crashlytics", "FirebaseCrashlytics"), ("Firebase/Database", "FirebaseDatabase"),
            ("Firebase/Firestore", "FirebaseFirestore"), ("Firebase/Functions", "FirebaseFunctions"),
            ("Firebase/InAppMessaging", "FirebaseInAppMessaging-Beta"), ("Firebase/Installations", "FirebaseInstallations"),
            ("Firebase/Messaging", "FirebaseMessaging"), ("Firebase/Performance", "FirebasePerformance"),
            ("Firebase/RemoteConfig", "FirebaseRemoteConfig"), ("Firebase/Storage", "FirebaseStorage"),
            ("FirebaseCore", "FirebaseCore"), ("FirebaseAnalytics", "FirebaseAnalytics"), ("FirebaseAuth", "FirebaseAuth"),
            ("FirebaseAppCheck", "FirebaseAppCheck"), ("FirebaseAppDistribution", "FirebaseAppDistribution-Beta"),
            ("FirebaseCrashlytics", "FirebaseCrashlytics"), ("FirebaseDatabase", "FirebaseDatabase"),
            ("FirebaseFirestore", "FirebaseFirestore"), ("FirebaseFunctions", "FirebaseFunctions"),
            ("FirebaseInAppMessaging", "FirebaseInAppMessaging-Beta"), ("FirebaseInstallations", "FirebaseInstallations"),
            ("FirebaseMessaging", "FirebaseMessaging"), ("FirebasePerformance", "FirebasePerformance"),
            ("FirebaseRemoteConfig", "FirebaseRemoteConfig"), ("FirebaseStorage", "FirebaseStorage"),
        ])
        add(gul, [
            ("GoogleUtilities/AppDelegateSwizzler", "GULAppDelegateSwizzler"), ("GoogleUtilities/Environment", "GULEnvironment"),
            ("GoogleUtilities/Logger", "GULLogger"), ("GoogleUtilities/MethodSwizzler", "GULMethodSwizzler"),
            ("GoogleUtilities/Network", "GULNetwork"), ("GoogleUtilities/NSData+zlib", "GULNSData"),
            ("GoogleUtilities/Reachability", "GULReachability"), ("GoogleUtilities/UserDefaults", "GULUserDefaults"),
        ])
        add("https://github.com/google/GoogleSignIn-iOS.git", [("GoogleSignIn", "GoogleSignIn"), ("GoogleSignInSwiftSupport", "GoogleSignInSwift")])
        add("https://github.com/google/gtm-session-fetcher.git", [
            ("GTMSessionFetcher", "GTMSessionFetcher"), ("GTMSessionFetcher/Core", "GTMSessionFetcherCore"),
            ("GTMSessionFetcher/Full", "GTMSessionFetcherFull"),
        ])
        add("https://github.com/openid/AppAuth-iOS.git", [
            ("AppAuth", "AppAuth"), ("AppAuth/Core", "AppAuthCore"), ("AppAuth/TV", "AppAuthTV"),
        ])
        add("https://github.com/google/GTMAppAuth.git", [("GTMAppAuth", "GTMAppAuth")])
        add("https://github.com/google/promises.git", [("PromisesObjC", "FBLPromises"), ("PromisesSwift", "Promises")])
        add("https://github.com/google/GoogleDataTransport.git", [("GoogleDataTransport", "GoogleDataTransport")])
        add("https://github.com/google/app-check.git", [("AppCheckCore", "AppCheckCore")])
        add("https://github.com/google/interop-ios-for-google-sdks.git", [("RecaptchaInterop", "RecaptchaInterop")])
        add("https://github.com/google/GoogleAppMeasurement.git", [("GoogleAppMeasurement", "GoogleAppMeasurement")])
        add("https://github.com/googlemaps/ios-maps-sdk.git", [("GoogleMaps", "GoogleMaps")])
        add("https://github.com/googlemaps/ios-places-sdk.git", [("GooglePlaces", "GooglePlaces")])
        add("https://github.com/googleads/swift-package-manager-google-mobile-ads.git", [("Google-Mobile-Ads-SDK", "GoogleMobileAds")])
        add("https://github.com/Alamofire/Alamofire.git", [("Alamofire", "Alamofire")])
        add("https://github.com/onevcat/Kingfisher.git", [("Kingfisher", "Kingfisher")])
        add("https://github.com/SnapKit/SnapKit.git", [("SnapKit", "SnapKit")])
        add("https://github.com/SDWebImage/SDWebImage.git", [("SDWebImage", "SDWebImage"), ("SDWebImage/Core", "SDWebImage"), ("SDWebImage/MapKit", "SDWebImageMapKit")])
        add("https://github.com/airbnb/lottie-spm.git", [("lottie-ios", "Lottie")])
        add("https://github.com/Moya/Moya.git", [("Moya", "Moya"), ("Moya/Core", "Moya"), ("Moya/Combine", "CombineMoya"), ("Moya/RxSwift", "RxMoya"), ("Moya/ReactiveSwift", "ReactiveMoya")])
        add("https://github.com/ReactiveX/RxSwift.git", [("RxSwift", "RxSwift"), ("RxCocoa", "RxCocoa"), ("RxRelay", "RxRelay")])
        add("https://github.com/Swinject/Swinject.git", [("Swinject", "Swinject")])
        add("https://github.com/SwiftyJSON/SwiftyJSON.git", [("SwiftyJSON", "SwiftyJSON")])
        add("https://github.com/kishikawakatsumi/KeychainAccess.git", [("KeychainAccess", "KeychainAccess")])
        add("https://github.com/krzyzanowskim/CryptoSwift.git", [("CryptoSwift", "CryptoSwift")])
        add("https://github.com/kean/Nuke.git", [("Nuke", "Nuke")])
        add("https://github.com/hackiftekhar/IQKeyboardManager.git", [("IQKeyboardManagerSwift", "IQKeyboardManagerSwift")])
        add("https://github.com/ChartsOrg/Charts.git", [("DGCharts", "DGCharts")])
        add("https://github.com/RevenueCat/purchases-ios.git", [("RevenueCat", "RevenueCat"), ("RevenueCatUI", "RevenueCatUI")])
        add("https://github.com/getsentry/sentry-cocoa.git", [("Sentry", "Sentry")])
        add("https://github.com/mixpanel/mixpanel-swift.git", [("Mixpanel-swift", "Mixpanel")])
        add("https://github.com/realm/realm-swift.git", [("Realm", "Realm"), ("RealmSwift", "RealmSwift")])
        add("https://github.com/apple/swift-protobuf.git", [("SwiftProtobuf", "SwiftProtobuf")])
        add("https://github.com/stripe/stripe-ios.git", [
            ("Stripe", "Stripe"), ("StripePayments", "StripePayments"), ("StripePaymentsUI", "StripePaymentsUI"),
            ("StripePaymentSheet", "StripePaymentSheet"), ("StripeApplePay", "StripeApplePay"),
        ])
        add("https://github.com/jdg/MBProgressHUD.git", [("MBProgressHUD", "MBProgressHUD")])
        add("https://github.com/ashleymills/Reachability.swift.git", [("ReachabilitySwift", "Reachability")])
        add("https://github.com/SwiftKickMobile/SwiftMessages.git", [("SwiftMessages", "SwiftMessages")])
        return e
    }()

    /// Entries for one pod: its own name and the activated specs that have an entry; a spec
    /// without one falls back to the pod's entry when looked up.
    static func entries(for pod: String, specs: [String]) -> [String: DependencyMapEntry] {
        var out: [String: DependencyMapEntry] = [:]
        for name in [pod] + specs {
            guard let k = entries[name] else { continue }
            out[name] = DependencyMapEntry(url: k.url, path: nil, product: k.product,
                                           package: DependencyMap.identityFor(k.url), rule: nil)
        }
        return out
    }
}
