# Play In-App Review (review-ktx 2.0.2) refers to an annotation from a newer
# play-services-basement than it brings in. Annotations aren't needed at run time, and
# R8 suggests exactly this rule (build/outputs/mapping/release/missing_rules.txt).
-dontwarn com.google.android.gms.common.annotation.NoNullnessRewrite
