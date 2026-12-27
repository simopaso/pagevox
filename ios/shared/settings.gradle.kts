// A build of its own, not a module of the Android project: the Android app's
// build (and Android Studio's sync of it) stays exactly as it was. Run it with the
// root wrapper: .\gradlew.bat -p ios\shared <task>
pluginManagement {
    repositories {
        gradlePluginPortal()
        mavenCentral()
    }
}

dependencyResolutionManagement {
    repositories {
        mavenCentral()
    }
}

rootProject.name = "pagevox-shared"
