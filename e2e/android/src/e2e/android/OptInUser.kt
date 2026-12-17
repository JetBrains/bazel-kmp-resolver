package e2e.android

import androidx.annotation.RequiresOptIn
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers

/** Compiles against the classes of an .aar (annotation-experimental) and of kotlinx-coroutines. */
object OptInUser {
    @RequiresOptIn annotation class Marker

    fun dispatcher(): CoroutineDispatcher = Dispatchers.Default
}
