/** An error whose `code` is safe to show to the app, which maps it to a translated message. */
export class HttpError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message?: string,
  ) {
    super(message ?? code);
  }
}
