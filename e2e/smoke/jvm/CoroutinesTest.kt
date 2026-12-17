package e2e

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext

/** Runs a coroutine on the default dispatcher with the resolved jars. */
fun main() {
    val result = runBlocking { withContext(Dispatchers.Default) { "resolved" } }
    check(result == "resolved") { result }
    println("kotlinx-coroutines ran: $result")
}
