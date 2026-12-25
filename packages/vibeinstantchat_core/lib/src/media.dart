enum MediaKind { photo, video }

/// The longest video.
const maxVideoTime = Duration(seconds: 10);

/// Ten seconds of video should be about 1.6 MB, but some phones ignore the
/// quality they are asked for.
const maxPhotoBytes = 400 * 1024, maxVideoBytes = 4 * 1024 * 1024;

int maxMediaBytes(MediaKind k) =>
    k == MediaKind.photo ? maxPhotoBytes : maxVideoBytes;
