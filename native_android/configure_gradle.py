import os

groovy_path = "android/app/build.gradle"
kts_path = "android/app/build.gradle.kts"

if os.path.exists(groovy_path):
    with open(groovy_path, "r") as f:
        content = f.read()
    signing_block = '''
    signingConfigs {
        release {
            storeFile file("release-key.jks")
            storePassword "BatteryChecker2026"
            keyAlias "batterychecker"
            keyPassword "BatteryChecker2026"
        }
    }
'''
    content = content.replace("buildTypes {", signing_block + "\n    buildTypes {", 1)
    content = content.replace("signingConfig = signingConfigs.debug", "signingConfig = signingConfigs.release")
    content = content.replace("signingConfig signingConfigs.debug", "signingConfig signingConfigs.release")
    with open(groovy_path, "w") as f:
        f.write(content)
elif os.path.exists(kts_path):
    with open(kts_path, "r") as f:
        content = f.read()
    signing_block = '''
    signingConfigs {
        create("release") {
            storeFile = file("release-key.jks")
            storePassword = "BatteryChecker2026"
            keyAlias = "batterychecker"
            keyPassword = "BatteryChecker2026"
        }
    }
'''
    content = content.replace("buildTypes {", signing_block + "\n    buildTypes {", 1)
    content = content.replace('signingConfig = signingConfigs.getByName("debug")', 'signingConfig = signingConfigs.getByName("release")')
    with open(kts_path, "w") as f:
        f.write(content)
