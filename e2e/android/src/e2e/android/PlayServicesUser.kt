package e2e.android

import com.google.android.gms.tasks.Task
import kotlinx.coroutines.tasks.await

/**
 * Compiles against a JAR (kotlinx-coroutines-play-services) and its exported AAR
 * (play-services-tasks).
 */
object PlayServicesUser {
    suspend fun awaitTask(task: Task<String>): String = task.await()
}
