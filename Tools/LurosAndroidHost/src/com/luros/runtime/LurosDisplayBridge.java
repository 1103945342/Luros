package com.luros.runtime;

import java.io.File;
import java.io.RandomAccessFile;
import java.net.DatagramPacket;
import java.net.DatagramSocket;
import java.net.InetAddress;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.MappedByteBuffer;
import java.nio.channels.FileChannel;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Direct zero-copy framebuffer + UDP touch bridge matching
 * Tools/LurosLinuxExec/src/display_proto.h ("LURD" v1, 540x1170 RGBA8888).
 */
public final class LurosDisplayBridge {
    public static final int MAGIC = 0x4C555244; /* "LURD" */
    public static final int VERSION = 1;
    public static final int FMT_RGBA8888 = 1;
    public static final int DATA_OFFSET = 4096;
    public static final int WIDTH = 540;
    public static final int HEIGHT = 1170;
    public static final int STRIDE = WIDTH * 4;
    public static final int BUF_SIZE = STRIDE * HEIGHT;
    public static final int TOTAL_SIZE = DATA_OFFSET + 2 * BUF_SIZE;

    public static final int TOUCH_DOWN = 0;
    public static final int TOUCH_MOVE = 1;
    public static final int TOUCH_UP = 2;
    public static final int TOUCH_CANCEL = 3;

    public interface TouchListener {
        void onTouch(int type, int pointerId, int x, int y, long timestampUs);
    }

    private final RandomAccessFile raf;
    private final MappedByteBuffer shm;
    private final byte[] rowScratch = new byte[BUF_SIZE];
    private final AtomicInteger seqCounter = new AtomicInteger(0);
    private volatile int activeBuf = 0;
    private volatile TouchListener touchListener;
    private DatagramSocket udpSocket;
    private Thread inputThread;

    public LurosDisplayBridge(String shmPath, int inputPort) throws Exception {
        File file = new File(shmPath);
        File parent = file.getParentFile();
        if (parent != null && !parent.exists()) {
            parent.mkdirs();
        }
        this.raf = new RandomAccessFile(file, "rw");
        this.raf.setLength(TOTAL_SIZE);
        this.shm = this.raf.getChannel().map(FileChannel.MapMode.READ_WRITE, 0, TOTAL_SIZE);
        this.shm.order(ByteOrder.LITTLE_ENDIAN);

        writeHeader(0, 0, 600);

        if (inputPort > 0) {
            startTouchListener(inputPort);
        }
    }

    private void writeHeader(int active, int seq, int fpsX10) {
        shm.putInt(0, MAGIC);
        shm.putInt(4, VERSION);
        shm.putInt(8, WIDTH);
        shm.putInt(12, HEIGHT);
        shm.putInt(16, STRIDE);
        shm.putInt(20, FMT_RGBA8888);
        shm.putInt(24, active);
        shm.putInt(28, seq);
        shm.putInt(32, fpsX10);
        shm.putInt(36, 0);
    }

    public synchronized int present(int[] pixels, int fpsX10) {
        int nextBuf = 1 - activeBuf;
        int offset = DATA_OFFSET + nextBuf * BUF_SIZE;

        int corner = pixels.length > 0 ? pixels[0] : 0;
        int nonBgCount = 0;
        int limit = Math.min(pixels.length, WIDTH * HEIGHT);

        int j = 0;
        for (int i = 0; i < limit; i++) {
            int argb = pixels[i];
            if (argb != corner) {
                nonBgCount++;
            }
            byte r = (byte) ((argb >> 16) & 0xFF);
            byte g = (byte) ((argb >> 8) & 0xFF);
            byte b = (byte) (argb & 0xFF);
            byte a = (byte) ((argb >> 24) & 0xFF);
            rowScratch[j++] = r;
            rowScratch[j++] = g;
            rowScratch[j++] = b;
            rowScratch[j++] = a == 0 ? (byte) 0xFF : a;
        }

        shm.position(offset);
        shm.put(rowScratch, 0, BUF_SIZE);

        activeBuf = nextBuf;
        int seq = seqCounter.incrementAndGet();
        shm.putInt(24, nextBuf);
        shm.putInt(28, seq);
        shm.putInt(32, fpsX10);
        return nonBgCount;
    }

    public void setTouchListener(TouchListener listener) {
        this.touchListener = listener;
    }

    private void startTouchListener(int port) {
        try {
            udpSocket = new DatagramSocket(port, InetAddress.getByName("127.0.0.1"));
        } catch (Exception e) {
            System.err.println("[LurosDisplayBridge] Failed to bind UDP touch port " + port + ": " + e);
            return;
        }
        inputThread = new Thread(() -> {
            byte[] buf = new byte[64];
            DatagramPacket pkt = new DatagramPacket(buf, buf.length);
            ByteBuffer bb = ByteBuffer.wrap(buf).order(ByteOrder.LITTLE_ENDIAN);
            while (!udpSocket.isClosed()) {
                try {
                    udpSocket.receive(pkt);
                    if (pkt.getLength() >= 24) {
                        bb.rewind();
                        int type = bb.getInt(0);
                        int pointerId = bb.getInt(4);
                        int x = bb.getInt(8);
                        int y = bb.getInt(12);
                        long ts = bb.getLong(16);
                        TouchListener l = touchListener;
                        if (l != null) {
                            l.onTouch(type, pointerId, x, y, ts);
                        }
                    }
                } catch (Exception ignored) {
                    if (udpSocket.isClosed()) break;
                }
            }
        }, "luros-touch-input");
        inputThread.setDaemon(true);
        inputThread.start();
    }

    public void close() {
        try {
            if (udpSocket != null) udpSocket.close();
        } catch (Exception ignored) {
        }
        try {
            raf.close();
        } catch (Exception ignored) {
        }
    }
}
