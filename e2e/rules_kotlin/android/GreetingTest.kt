package example

import org.junit.Assert.assertEquals
import org.junit.Test

class GreetingTest {
    @Test
    fun hasOneKotlinRuntime() {
        val copies = checkNotNull(javaClass.classLoader).getResources("kotlin/Unit.class").toList()
        assertEquals(copies.toString(), 1, copies.size)
    }

    @Test
    fun readsInitialMessage() {
        assertEquals("Hello, Kotlin!", Greeting("Kotlin").text())
    }
}
