package example

import androidx.lifecycle.MutableLiveData

class Greeting(name: String) {
    private val message = MutableLiveData("Hello, $name!")

    fun text(): String? = message.value
}
