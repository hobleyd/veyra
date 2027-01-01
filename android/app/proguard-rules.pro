# Called from Rust by name.
-keep class au.com.sharpblue.veyra.tv.core.NativeEngine { *; }
# Called from the slideshow page.
-keepclassmembers class * { @android.webkit.JavascriptInterface <methods>; }
