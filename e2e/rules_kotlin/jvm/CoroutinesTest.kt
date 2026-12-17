package example

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Test

class CoroutinesTest {
    @Test
    fun hasOneKotlinRuntime() {
        val copies = checkNotNull(javaClass.classLoader).getResources("kotlin/Unit.class").toList()
        assertEquals(copies.toString(), 1, copies.size)
    }

    @Test
    fun runsOnDefaultDispatcher() = runBlocking {
        val result = withContext(Dispatchers.Default) { "Hello from Kotlin" }
        assertEquals("Hello from Kotlin", result)
    }
}
