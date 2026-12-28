import org.jetbrains.kotlin.gradle.plugin.mpp.apple.XCFramework

// The Android app's pure text logic, compiled for iOS. The source files are the
// Android app's own, read in place (not copied), so a fix there is a fix here: both
// apps split, clean and section a page the same way, and keep one set of tests.
// Only files with no Android or JVM imports can be listed: that is why the page
// scripts live in PageScriptSources.kt, apart from the WebView code that runs them.
plugins {
    kotlin("multiplatform") version "2.5.0"
}

private val sharedFromAndroid = listOf(
    "SentenceSplitter.kt",
    "NarrationText.kt",
    "TextDocument.kt",
    "ReadingPlace.kt",
    "PageScriptSources.kt",
)

kotlin {
    // The JVM target is only for running the tests on a PC without a Mac.
    jvm()

    val xcf = XCFramework("PageVoxCore")
    listOf(iosArm64(), iosSimulatorArm64()).forEach {
        it.binaries.framework {
            baseName = "PageVoxCore"
            isStatic = true
            xcf.add(this)
        }
    }

    sourceSets {
        commonMain {
            kotlin.srcDir("../../app/src/main/java")
            kotlin.srcDir("src/commonMain/kotlin")
            kotlin.include(sharedFromAndroid.map { "fi/paso/pagevox/$it" })
            kotlin.include("fi/paso/pagevox/shared/**")
        }
        commonTest {
            // The Android unit tests of those files, run as they are. They use
            // JUnit 4's names, which src/commonTest maps onto kotlin.test.
            kotlin.srcDir("../../app/src/test/java")
            kotlin.srcDir("src/commonTest/kotlin")
            kotlin.include(sharedFromAndroid.map { "fi/paso/pagevox/" + it.removeSuffix(".kt") + "Test.kt" })
            // (PageScriptSourcesTest.kt doesn't exist: the scripts need a browser.)
            kotlin.include("org/junit/**")
            // The tests of what only the iPhone app uses (series, pronunciation).
            kotlin.include("fi/paso/pagevox/shared/**")
            dependencies {
                implementation(kotlin("test"))
            }
        }
        jvmTest {
            dependencies {
                // JUnit 5, not 4: JUnit 4 would bring the real org.junit classes,
                // which src/commonTest declares for the iOS tests.
                implementation(kotlin("test-junit5"))
            }
        }
    }
}

tasks.withType<Test>().configureEach {
    useJUnitPlatform()
}
