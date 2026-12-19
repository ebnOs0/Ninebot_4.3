#include <jni.h>
#include <stdlib.h>
#include "N3Container.c"
JNIEXPORT jint JNICALL Java_com_example_carwithin_N3Native_inspect(JNIEnv *env,jclass cls,jbyteArray input) {
    jsize n=(*env)->GetArrayLength(env,input);
    if(n<136 || n>28*1024*1024) return -1;
    uint8_t *scratch=malloc(n);
    if(!scratch) return -1;
    (*env)->GetByteArrayRegion(env,input,0,n,(jbyte*)scratch);
    int result=n3InspectOTA(scratch,n);
    free(scratch);
    return result;
}
