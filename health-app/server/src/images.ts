import crypto from "node:crypto";
import fs from "node:fs/promises";
import path from "node:path";
import { HttpError } from "./errors.js";

export type ImageMediaType = "image/jpeg" | "image/png" | "image/webp";

export const MAX_IMAGES_PER_MESSAGE = 3;
export const MAX_IMAGE_BYTES = 5 * 1024 * 1024;

const EXTENSIONS: Record<ImageMediaType, string> = {
  "image/jpeg": "jpg",
  "image/png": "png",
  "image/webp": "webp",
};

/** Identifies the format from the file's own bytes rather than trusting the client. */
export function sniffMediaType(bytes: Buffer): ImageMediaType | null {
  if (bytes.length > 3 && bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff) return "image/jpeg";
  if (bytes.length > 8 && bytes.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) {
    return "image/png";
  }
  if (bytes.length > 12 && bytes.toString("latin1", 0, 4) === "RIFF" && bytes.toString("latin1", 8, 12) === "WEBP") {
    return "image/webp";
  }
  return null;
}

export interface DecodedImage {
  mediaType: ImageMediaType;
  bytes: Buffer;
}

export function decodeImage(base64: string): DecodedImage {
  // Accept a data: URL as well as bare base64.
  const data = base64.startsWith("data:") ? base64.slice(base64.indexOf(",") + 1) : base64;
  const bytes = Buffer.from(data, "base64");
  if (bytes.length === 0) throw new HttpError(400, "invalid_image");
  if (bytes.length > MAX_IMAGE_BYTES) throw new HttpError(413, "image_too_large");
  const mediaType = sniffMediaType(bytes);
  if (!mediaType) throw new HttpError(400, "invalid_image");
  return { mediaType, bytes };
}

export class ImageStore {
  constructor(private readonly dir: string) {}

  async init(): Promise<void> {
    await fs.mkdir(this.dir, { recursive: true });
  }

  async save(image: DecodedImage): Promise<string> {
    const fileName = `${crypto.randomUUID()}.${EXTENSIONS[image.mediaType]}`;
    await fs.writeFile(path.join(this.dir, fileName), image.bytes, { mode: 0o600 });
    return fileName;
  }

  async read(fileName: string): Promise<Buffer> {
    return fs.readFile(this.resolve(fileName));
  }

  async remove(fileNames: string[]): Promise<void> {
    await Promise.all(fileNames.map((name) => fs.rm(this.resolve(name), { force: true })));
  }

  private resolve(fileName: string): string {
    // File names come from our own database, but never let one escape the directory.
    return path.join(this.dir, path.basename(fileName));
  }
}
