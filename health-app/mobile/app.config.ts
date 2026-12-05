import type { ExpoConfig } from "expo/config";

// Trial builds (APP_VARIANT=trial) may be pointed at a backend on the local
// network over plain http, which Android blocks by default. Release builds
// keep the default and therefore require https.
const isTrial = process.env.APP_VARIANT === "trial";

const config: ExpoConfig = {
  ...({
    "name": "សុខភាព AI",
    "slug": "health-ai-kh",
    "scheme": "healthaikh",
    "version": "1.0.0",
    "orientation": "portrait",
    "icon": "./assets/icon.png",
    "userInterfaceStyle": "light",
    "ios": {
      "supportsTablet": false,
      "bundleIdentifier": "com.example.healthaikh",
      "infoPlist": {
        "ITSAppUsesNonExemptEncryption": false
      }
    },
    "android": {
      "package": "com.example.healthaikh",
      "adaptiveIcon": {
        "backgroundColor": "#E6F4FE",
        "foregroundImage": "./assets/android-icon-foreground.png",
        "backgroundImage": "./assets/android-icon-background.png",
        "monochromeImage": "./assets/android-icon-monochrome.png"
      },
      "predictiveBackGestureEnabled": false
    },
    "web": {
      "favicon": "./assets/favicon.png",
      "bundler": "metro",
      "output": "single"
    }
  } as ExpoConfig),
  plugins: [
    ...([
      "expo-router",
      "expo-secure-store",
      "expo-font",
      "expo-localization",
      [
        "expo-image-picker",
        {
          "cameraPermission": "Take photos of a symptom, such as a rash or wound, to send to the health assistant.",
          "photosPermission": "Choose photos of a symptom to send to the health assistant.",
          "microphonePermission": false
        }
      ]
    ] as NonNullable<ExpoConfig["plugins"]>),
    ["expo-build-properties", { android: { usesCleartextTraffic: isTrial } }],
  ],
};

export default config;
