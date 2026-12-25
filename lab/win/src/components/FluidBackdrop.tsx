import { useEffect, useRef } from 'react';

interface FluidBackdropProps {
  coverUrl?: string | null;
}

type RGB = [number, number, number];

const DEFAULT_PALETTE: RGB[] = [
  [36, 42, 68],
  [78, 36, 66],
  [28, 56, 76],
  [58, 30, 52],
];

function extractColors(url: string): Promise<RGB[] | null> {
  return new Promise((resolve) => {
    const img = new Image();
    img.crossOrigin = 'anonymous';
    img.onload = () => {
      try {
        const sample = document.createElement('canvas');
        sample.width = 4;
        sample.height = 4;
        const ctx = sample.getContext('2d');
        if (!ctx) {
          resolve(null);
          return;
        }
        ctx.drawImage(img, 0, 0, 4, 4);
        const data = ctx.getImageData(0, 0, 4, 4).data;
        const picks = [0, 3, 12, 15];
        const out: RGB[] = picks.map((idx) => {
          let r = data[idx * 4];
          let g = data[idx * 4 + 1];
          let b = data[idx * 4 + 2];
          // 提饱和 + 压亮度上限，保证白色歌词始终高对比可读
          const luma = 0.299 * r + 0.587 * g + 0.114 * b;
          const boost = 1.3;
          const scale = luma > 150 ? 150 / luma : 1;
          r = Math.min(200, Math.max(18, Math.round((luma + (r - luma) * boost) * scale)));
          g = Math.min(200, Math.max(18, Math.round((luma + (g - luma) * boost) * scale)));
          b = Math.min(200, Math.max(18, Math.round((luma + (b - luma) * boost) * scale)));
          return [r, g, b];
        });
        resolve(out);
      } catch {
        resolve(null);
      }
    };
    img.onerror = () => resolve(null);
    img.src = url;
  });
}

/// 轻量流体渐变画布背景：用 128×72 低分辨率画布绘制 4 团缓慢漂移的径向色彩球并平滑拉伸，
/// 零色带、极低 GPU 占用，换歌时丝滑过渡配色。
export default function FluidBackdrop({ coverUrl }: FluidBackdropProps) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const currentColors = useRef<RGB[]>(DEFAULT_PALETTE.map((c) => [...c] as RGB));
  const targetColors = useRef<RGB[]>(DEFAULT_PALETTE.map((c) => [...c] as RGB));

  useEffect(() => {
    let cancelled = false;
    if (!coverUrl) {
      targetColors.current = DEFAULT_PALETTE.map((c) => [...c] as RGB);
      return;
    }
    void extractColors(coverUrl).then((colors) => {
      if (cancelled || !colors) return;
      targetColors.current = colors;
    });
    return () => {
      cancelled = true;
    };
  }, [coverUrl]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    const ctx = canvas.getContext('2d');
    if (!ctx) return;

    let raf = 0;
    let lastDraw = 0;

    const draw = (now: number) => {
      raf = requestAnimationFrame(draw);
      if (now - lastDraw < 33) return; // 30fps 足够丝滑且省电
      lastDraw = now;

      const cur = currentColors.current;
      const tgt = targetColors.current;
      for (let i = 0; i < 4; i += 1) {
        for (let c = 0; c < 3; c += 1) {
          cur[i][c] += (tgt[i][c] - cur[i][c]) * 0.04;
        }
      }

      const w = canvas.width;
      const h = canvas.height;
      const t = now * 0.00022;

      ctx.fillStyle = '#0b0d13';
      ctx.fillRect(0, 0, w, h);
      ctx.globalCompositeOperation = 'lighter';

      const orbs = [
        { x: w * (0.28 + 0.18 * Math.sin(t)), y: h * (0.32 + 0.18 * Math.cos(t * 0.85)), r: w * 0.72, color: cur[0] },
        { x: w * (0.74 + 0.16 * Math.cos(t * 0.9 + 1.2)), y: h * (0.28 + 0.2 * Math.sin(t * 0.7)), r: w * 0.68, color: cur[1] },
        { x: w * (0.35 + 0.2 * Math.cos(t * 0.75 + 2.4)), y: h * (0.75 + 0.16 * Math.sin(t * 1.05)), r: w * 0.76, color: cur[2] },
        { x: w * (0.72 + 0.18 * Math.sin(t * 0.8 + 3.6)), y: h * (0.72 + 0.18 * Math.cos(t * 0.9)), r: w * 0.7, color: cur[3] },
      ];

      for (const orb of orbs) {
        const [r, g, b] = orb.color;
        const grad = ctx.createRadialGradient(orb.x, orb.y, 0, orb.x, orb.y, orb.r);
        grad.addColorStop(0, `rgba(${Math.round(r)}, ${Math.round(g)}, ${Math.round(b)}, 0.75)`);
        grad.addColorStop(0.55, `rgba(${Math.round(r)}, ${Math.round(g)}, ${Math.round(b)}, 0.28)`);
        grad.addColorStop(1, 'rgba(0, 0, 0, 0)');
        ctx.fillStyle = grad;
        ctx.fillRect(0, 0, w, h);
      }
      ctx.globalCompositeOperation = 'source-over';
    };

    raf = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(raf);
  }, []);

  return (
    <div className="now-view__backdrop" aria-hidden="true">
      <canvas ref={canvasRef} className="fluid-backdrop__canvas" width={128} height={72} />
      {coverUrl ? <img className="now-view__bg-img now-view__bg-img--a" src={coverUrl} alt="" /> : null}
      <div className="now-view__scrim" />
    </div>
  );
}
