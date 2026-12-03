package example

import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

fun main() = runBlocking {
    val greeting = launch {
        delay(100)
        println("Hello from kotlinx.coroutines!")
    }

    println("Launched coroutine")
    greeting.join()
}
