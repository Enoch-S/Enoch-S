import { ImageManipulator, SaveFormat } from "expo-image-manipulator";
import * as ImagePicker from "expo-image-picker";

export interface Photo {
  /** Local URI, for showing the photo in the app. */
  uri: string;
  /** JPEG data, for sending to the server. */
  base64: string;
}

export class CameraDeniedError extends Error {}

// Larger than this adds upload time and cost without helping the model see more.
const MAX_EDGE = 1568;

async function prepare(asset: ImagePicker.ImagePickerAsset): Promise<Photo> {
  const context = ImageManipulator.manipulate(asset.uri);
  if (Math.max(asset.width, asset.height) > MAX_EDGE) {
    context.resize(asset.width >= asset.height ? { width: MAX_EDGE } : { height: MAX_EDGE });
  }
  const rendered = await context.renderAsync();
  const saved = await rendered.saveAsync({ format: SaveFormat.JPEG, compress: 0.75, base64: true });
  if (!saved.base64) throw new Error("Image could not be encoded");
  return { uri: saved.uri, base64: saved.base64 };
}

export async function takePhoto(): Promise<Photo | null> {
  const permission = await ImagePicker.requestCameraPermissionsAsync();
  if (!permission.granted) throw new CameraDeniedError();
  const result = await ImagePicker.launchCameraAsync({ mediaTypes: ["images"], quality: 1 });
  const asset = result.assets?.[0];
  return result.canceled || !asset ? null : prepare(asset);
}

export async function choosePhoto(): Promise<Photo | null> {
  const result = await ImagePicker.launchImageLibraryAsync({ mediaTypes: ["images"], quality: 1 });
  const asset = result.assets?.[0];
  return result.canceled || !asset ? null : prepare(asset);
}
