// JUnit 4's names over kotlin.test, so the Android app's unit tests run unchanged
// on iOS, where there is no JUnit. Only what those tests use.
package org.junit

typealias Test = kotlin.test.Test

object Assert {
    fun assertEquals(expected: Any?, actual: Any?) = kotlin.test.assertEquals(expected, actual)
    fun assertEquals(message: String?, expected: Any?, actual: Any?) =
        kotlin.test.assertEquals(expected, actual, message)
    fun assertTrue(condition: Boolean) = kotlin.test.assertTrue(condition)
    fun assertTrue(message: String?, condition: Boolean) = kotlin.test.assertTrue(condition, message)
    fun assertFalse(condition: Boolean) = kotlin.test.assertFalse(condition)
    fun assertFalse(message: String?, condition: Boolean) = kotlin.test.assertFalse(condition, message)
    fun assertSame(expected: Any?, actual: Any?) = kotlin.test.assertSame(expected, actual)
    fun assertSame(message: String?, expected: Any?, actual: Any?) =
        kotlin.test.assertSame(expected, actual, message)
}
