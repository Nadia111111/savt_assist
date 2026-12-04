# Flutter & Android R8 / ProGuard rules
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod

# Keep MainActivity and app classes accessed via reflection/channels
-keep class com.savt.savt_control_panel.** { *; }

# Flutter Local Notifications (uses Gson / reflection for scheduled notification payloads)
-keep class com.dexterous.** { *; }

# Flutter Secure Storage / Tink
-keep class com.it_nomads.fluttersecurestorage.** { *; }
-dontwarn com.google.crypto.tink.**

# Common third-party annotation warnings
-dontwarn javax.annotation.**
-dontwarn org.slf4j.**
-dontwarn org.codehaus.mojo.animal_sniffer.IgnoreJRERequirement
