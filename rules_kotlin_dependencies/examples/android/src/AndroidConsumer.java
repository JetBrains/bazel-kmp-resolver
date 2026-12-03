package example;

import android.content.Context;
import androidx.annotation.RequiresApi;
import androidx.annotation.experimental.Experimental;
import androidx.core.content.ContextCompat;

@Experimental(level = Experimental.Level.WARNING)
@interface ExperimentalApi {}

public final class AndroidConsumer {
    private AndroidConsumer() {}

    @RequiresApi(28)
    public static java.util.concurrent.Executor mainExecutor(Context context) {
        return ContextCompat.getMainExecutor(context);
    }
}