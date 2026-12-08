allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val androidBuild = rootProject.layout.buildDirectory.dir("../../build").get()
rootProject.layout.buildDirectory.value(androidBuild)
subprojects {
    layout.buildDirectory.value(androidBuild.dir(name))
    evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
