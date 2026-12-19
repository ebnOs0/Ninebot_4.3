package com.example.carwithin;
final class N3Native {
    static { System.loadLibrary("n3"); }
    static native int inspect(byte[] input);
}
