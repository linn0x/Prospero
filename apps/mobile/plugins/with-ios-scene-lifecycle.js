const { withAppDelegate, withInfoPlist } = require("expo/config-plugins");

/**
 * Adopt the UIScene lifecycle on iOS.
 *
 * Apps linked against the iOS 27 SDK are killed at launch
 * (`_UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption`, SIGTRAP)
 * unless they declare a UIApplicationSceneManifest. Expo's AppDelegate template
 * still creates its own UIWindow, so this plugin moves window creation and
 * React Native startup into a SceneDelegate, and forwards URLs / user
 * activities (e.g. `prospero://pair?...`) that now arrive on the scene instead
 * of the application delegate.
 */

const WINDOW_START = `#if os(iOS) || os(tvOS)
    window = UIWindow(frame: UIScreen.main.bounds)
    factory.startReactNative(
      withModuleName: "main",
      in: window,
      launchOptions: launchOptions)
#endif`;

const SCENE_DELEGATE = `
// Added by plugins/with-ios-scene-lifecycle.js
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene,
          let appDelegate = UIApplication.shared.delegate as? AppDelegate,
          let factory = appDelegate.reactNativeFactory else { return }

    let window = UIWindow(windowScene: windowScene)
    self.window = window
    appDelegate.window = window

    var launchOptions = appDelegate.launchOptions ?? [:]
    if let url = connectionOptions.urlContexts.first?.url {
      launchOptions[.url] = url
    }
    factory.startReactNative(withModuleName: "main", in: window, launchOptions: launchOptions)

    for activity in connectionOptions.userActivities {
      _ = RCTLinkingManager.application(UIApplication.shared, continue: activity, restorationHandler: { _ in })
    }
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    for context in URLContexts {
      _ = RCTLinkingManager.application(UIApplication.shared, open: context.url, options: [:])
    }
  }

  func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    _ = RCTLinkingManager.application(UIApplication.shared, continue: userActivity, restorationHandler: { _ in })
  }
}
`;

function replaceOnce(source, anchor, replacement) {
  if (!source.includes(anchor)) {
    throw new Error(`with-ios-scene-lifecycle: AppDelegate template changed, anchor not found:\n${anchor}`);
  }
  return source.replace(anchor, replacement);
}

function patchAppDelegate(source) {
  if (source.includes("class SceneDelegate")) return source;
  let out = source;
  out = replaceOnce(
    out,
    "  var reactNativeFactory: RCTReactNativeFactory?\n",
    "  var reactNativeFactory: RCTReactNativeFactory?\n  var launchOptions: [UIApplication.LaunchOptionsKey: Any]?\n",
  );
  out = replaceOnce(
    out,
    WINDOW_START,
    "    // Window + React Native start in SceneDelegate (UIScene lifecycle).\n    self.launchOptions = launchOptions",
  );
  return out + SCENE_DELEGATE;
}

module.exports = function withIosSceneLifecycle(config) {
  config = withInfoPlist(config, (plistConfig) => {
    plistConfig.modResults.UIApplicationSceneManifest = {
      UIApplicationSupportsMultipleScenes: false,
      UISceneConfigurations: {
        UIWindowSceneSessionRoleApplication: [
          {
            UISceneConfigurationName: "Default Configuration",
            UISceneDelegateClassName: "$(PRODUCT_MODULE_NAME).SceneDelegate",
          },
        ],
      },
    };
    return plistConfig;
  });
  return withAppDelegate(config, (delegateConfig) => {
    if (delegateConfig.modResults.language !== "swift") {
      throw new Error("with-ios-scene-lifecycle: expected a Swift AppDelegate");
    }
    delegateConfig.modResults.contents = patchAppDelegate(delegateConfig.modResults.contents);
    return delegateConfig;
  });
};
