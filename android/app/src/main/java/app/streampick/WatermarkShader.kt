package app.streampick

import android.opengl.GLES20
import androidx.compose.ui.geometry.Rect
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.Size
import androidx.media3.effect.BaseGlShaderProgram

internal class WatermarkShader(hdr: Boolean, regions: List<Rect>) : BaseGlShaderProgram(hdr, 1) {
    private val masks = regions.map { floatArrayOf(it.left, 1f - it.bottom, it.right, 1f - it.top) }
    private val empty = FloatArray(4)
    private val program = try {
        GlProgram(VERTEX, FRAGMENT).apply {
            setBufferAttribute("position", GlUtil.getNormalizedCoordinateBounds(), 4)
        }
    } catch (e: GlUtil.GlException) {
        throw VideoFrameProcessingException.from(e)
    }

    override fun configure(inputWidth: Int, inputHeight: Int): Size {
        program.setFloatsUniform("pixels", floatArrayOf(inputWidth.toFloat(), inputHeight.toFloat()))
        return Size(inputWidth, inputHeight)
    }

    override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
        // Cover both corners for 100 ms on each side of a switch.
        val phase = presentationTimeUs % 10_000_000L
        val first = masks.size == 1 || phase <= 5_100_000L || phase >= 9_900_000L
        val second = masks.size > 1 && (phase >= 4_900_000L ||
            (presentationTimeUs >= 10_000_000L && phase <= 100_000L))
        program.use()
        program.setSamplerTexIdUniform("frame", inputTexId, 0)
        program.setFloatsUniform("maskA", if (first) masks.first() else empty)
        program.setFloatsUniform("maskB", if (second) masks.last() else empty)
        program.bindAttributesAndUniforms()
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4)
        GlUtil.checkGlError()
    }

    override fun release() {
        try {
            program.delete()
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException.from(e)
        } finally {
            super.release()
        }
    }

    private companion object {
        const val VERTEX = """
            attribute vec4 position;
            varying vec2 uv;
            void main() {
                gl_Position = position;
                uv = position.xy * 0.5 + 0.5;
            }
        """

        // Inverse distance weighting preserves nearby contours at the four edges.
        const val FRAGMENT = """
            precision highp float;
            uniform sampler2D frame;
            uniform vec2 pixels;
            uniform vec4 maskA;
            uniform vec4 maskB;
            varying vec2 uv;

            bool inside(vec4 r) {
                return all(greaterThanEqual(uv, r.xy)) && all(lessThanEqual(uv, r.zw));
            }

            vec4 fillRegion(vec4 r) {
                vec2 gap = 1.5 / pixels;
                vec4 distances = vec4(uv - r.xy, r.zw - uv) * pixels.xyxy + 1.5;
                vec4 w = 1.0 / (distances * distances);
                vec4 color = texture2D(frame, vec2(r.x - gap.x, uv.y)) * w.x
                           + texture2D(frame, vec2(uv.x, r.y - gap.y)) * w.y
                           + texture2D(frame, vec2(r.z + gap.x, uv.y)) * w.z
                           + texture2D(frame, vec2(uv.x, r.w + gap.y)) * w.w;
                return color / dot(w, vec4(1.0));
            }

            void main() {
                if (inside(maskA)) gl_FragColor = fillRegion(maskA);
                else if (inside(maskB)) gl_FragColor = fillRegion(maskB);
                else gl_FragColor = texture2D(frame, uv);
            }
        """
    }
}
