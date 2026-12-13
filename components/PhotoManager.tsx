"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";

type Photo = { id: string; path: string; url: string | null };

const MAX_PHOTOS = 6;
const MAX_SIDE = 1600; // pixels on the longest side after resizing
const MAX_BYTES = 5 * 1024 * 1024; // the storage bucket's limit

// Shrinks a photo in the browser and re-saves it as a JPEG. This makes big
// phone photos fit the size limit, and it drops hidden data such as GPS
// location, because only the pixels are copied.
async function prepare(file: File): Promise<Blob> {
  let source: ImageBitmap | HTMLImageElement;
  try {
    source = await createImageBitmap(file, { imageOrientation: "from-image" } as ImageBitmapOptions);
  } catch {
    source = await new Promise<HTMLImageElement>((resolve, reject) => {
      const img = new Image();
      img.onload = () => resolve(img);
      img.onerror = () => reject(new Error("unreadable"));
      img.src = URL.createObjectURL(file);
    });
  }
  const w = "naturalWidth" in source ? source.naturalWidth : source.width;
  const h = "naturalHeight" in source ? source.naturalHeight : source.height;
  const scale = Math.min(1, MAX_SIDE / Math.max(w, h));
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(w * scale);
  canvas.height = Math.round(h * scale);
  const ctx = canvas.getContext("2d");
  if (!ctx) throw new Error("no canvas");
  ctx.drawImage(source, 0, 0, canvas.width, canvas.height);
  const blob = await new Promise<Blob | null>((resolve) => canvas.toBlob(resolve, "image/jpeg", 0.85));
  if (!blob) throw new Error("encode failed");
  return blob;
}

// Upload, reorder and remove profile photos. Files go straight from the
// browser to Supabase Storage, into a folder named after the user (the
// database enforces that).
export default function PhotoManager({ userId, photos }: { userId: string; photos: Photo[] }) {
  const router = useRouter();
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  async function upload(files: File[]) {
    setError(null);
    const room = MAX_PHOTOS - photos.length;
    const chosen = files.slice(0, room);
    if (chosen.length === 0) return setError(`You can have up to ${MAX_PHOTOS} photos.`);

    const supabase = createClient();
    for (let i = 0; i < chosen.length; i++) {
      setBusy(`Uploading ${i + 1} of ${chosen.length}…`);
      let blob: Blob;
      try {
        blob = await prepare(chosen[i]);
      } catch {
        setError(`Couldn't read "${chosen[i].name}". Try a JPG or PNG photo.`);
        continue;
      }
      if (blob.size > MAX_BYTES) {
        setError(`"${chosen[i].name}" is still too big after shrinking. Try a different photo.`);
        continue;
      }
      const path = `${userId}/${crypto.randomUUID()}.jpg`;
      const { error: upErr } = await supabase.storage.from("photos").upload(path, blob, { contentType: "image/jpeg" });
      if (upErr) {
        setError(`Upload failed: ${upErr.message}`);
        continue;
      }
      const { error: rowErr } = await supabase
        .from("photos")
        .insert({ profile_id: userId, path, position: photos.length + i });
      if (rowErr) setError(`Saving failed: ${rowErr.message}`);
    }
    setBusy(null);
    if (chosen.length < files.length) setError(`Only ${room} more photo${room === 1 ? "" : "s"} fit. Remove one to add more.`);
    router.refresh();
  }

  async function makeBadgePhoto(photo: Photo) {
    setError(null);
    setBusy("Updating your badge…");
    const supabase = createClient();
    const order = [photo, ...photos.filter((p) => p.id !== photo.id)];
    for (let i = 0; i < order.length; i++) {
      const { error: posErr } = await supabase.from("photos").update({ position: i }).eq("id", order[i].id);
      if (posErr) {
        setError(`Couldn't reorder: ${posErr.message}`);
        break;
      }
    }
    setBusy(null);
    router.refresh();
  }

  async function remove(photo: Photo) {
    setError(null);
    setBusy("Removing…");
    const supabase = createClient();
    await supabase.storage.from("photos").remove([photo.path]);
    const { error: rowErr } = await supabase.from("photos").delete().eq("id", photo.id);
    setBusy(null);
    if (rowErr) return setError(`Couldn't remove it: ${rowErr.message}`);
    router.refresh();
  }

  return (
    <div>
      <div className="photo-grid">
        {photos.map((p, i) => (
          <div key={p.id} className="photo-tile">
            {p.url ? (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={p.url} alt={`Your photo ${i + 1}`} />
            ) : (
              <span>Photo {i + 1}</span>
            )}
            {i === 0 ? (
              <span className="photo-main">BADGE PHOTO</span>
            ) : (
              <button type="button" className="photo-make-main" onClick={() => makeBadgePhoto(p)} disabled={!!busy}>
                Use on badge
              </button>
            )}
            <button type="button" className="photo-remove" onClick={() => remove(p)} disabled={!!busy}>
              Remove
            </button>
          </div>
        ))}
        {photos.length < MAX_PHOTOS && (
          <label className="photo-tile photo-add">
            <span>{busy ?? "+ Add photos"}</span>
            <input
              type="file"
              accept="image/*"
              multiple
              className="sr-only"
              disabled={!!busy}
              onChange={(e) => {
                // Copy the list before clearing the input, so the same photo can be picked again later.
                const files: File[] = Array.from(e.target.files ?? []);
                e.target.value = "";
                if (files.length > 0) upload(files);
              }}
            />
          </label>
        )}
      </div>
      {busy && photos.length >= MAX_PHOTOS && <p className="hint">{busy}</p>}
      {error && (
        <p className="alert" role="alert" style={{ marginTop: 12 }}>
          {error}
        </p>
      )}
      <p className="hint">
        Up to {MAX_PHOTOS} photos. Your first one goes on your badge. Photos are resized on your device and hidden
        location data is removed before upload.
      </p>
    </div>
  );
}
