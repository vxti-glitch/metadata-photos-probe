// Dart · error_catalog.dart · Flutter · customer-facing symptoms and recovery steps
part of '../settings_screen.dart';

class ErrorGuideItem {
  const ErrorGuideItem({
    required this.code,
    required this.title,
    required this.category,
    required this.cause,
    required this.steps,
    required this.proTip,
  });

  final String code;
  final String title;
  final String category;
  final String cause;
  final List<String> steps;
  final String proTip;
}

const List<ErrorGuideItem> kErrorGuideCatalog = [
  ErrorGuideItem(
    code: 'ERR_DATE_FMT',
    title: 'Invalid Date or Timestamp Format',
    category: 'Dates',
    cause: 'Timestamps must strictly adhere to EXIF or ISO 8601 formatting. Freeform text, missing leading zeros, or colloquial separators are rejected by native parsers.',
    steps: [
      'For photos (JPEG/PNG/HEIC): Format as "YYYY:MM:DD HH:MM:SS" (e.g. 2026:10:10 14:30:00).',
      'For videos (MP4/MOV): Format as ISO 8601 with timezone offset (e.g. 2026-10-10T14:30:00-04:00).',
      'Choose Keep original, Set, or Randomize in the date controls. Review the resulting changes before creating the edited copy.',
    ],
    proTip: 'Use 24-hour time notation (00–23) and always include two-digit month, day, hour, minute, and second numbers.',
  ),
  ErrorGuideItem(
    code: 'ERR_GPS_BOUNDS',
    title: 'Coordinates Out of Range',
    category: 'Location',
    cause: 'Geographic coordinates must fall within standard physical boundaries: Latitude between -90.0 and +90.0, and Longitude between -180.0 and +180.0.',
    steps: [
      'Enter coordinates in pure decimal degrees (e.g. 37.7749 and -122.4194).',
      'Omit degree symbols (°), minutes (\'), seconds ("), and cardinal direction letters (N, S, E, W).',
      'Use a negative sign (-) to represent South latitudes or West longitudes.',
    ],
    proTip: 'Use Pick location when available, then review the latitude and longitude before creating the copy.',
  ),
  ErrorGuideItem(
    code: 'ERR_MEDIA_INTEGRITY',
    title: 'Media or Metadata Integrity Check Failed',
    category: 'Integrity',
    cause: 'The editor could not verify that the requested metadata change preserved the media and unrelated metadata. No processed output is available when a required check fails. This can be caused by an unsupported container layout, a readback mismatch, or a failed preservation check.',
    steps: [
      'Keep the original file and retry with only fields supported for its format.',
      'If the error repeats, use a separate clean copy of the file to check whether its container structure is supported.',
      'Use the error code and optional Details report when sharing a diagnostic; do not send private media or location data.',
    ],
    proTip: 'A successful metadata readback alone does not prove media integrity. Incomplete verification remains disclosed and requires your acknowledgment before export.',
  ),
  ErrorGuideItem(
    code: 'ERR_PROCESSING',
    title: 'Processing Could Not Complete',
    category: 'Processing',
    cause: 'The native media engine could not complete the requested operation or the current session/output token is no longer available. A failed operation does not change the imported original.',
    steps: [
      'Retry startup if the message asks you to refresh local history.',
      'Re-import the original and try one supported metadata change.',
      'If the error repeats, share the error code and safe diagnostic stage without sharing private media or location data.',
    ],
    proTip: 'Cancellation can finish after native file work settles. The app reconciles its local history before enabling export again.',
  ),
  ErrorGuideItem(
    code: 'ERR_FIELD_CONFLICT',
    title: 'Conflicting Set & Remove Directives',
    category: 'System',
    cause: 'A metadata field cannot be simultaneously targeted for writing a new value and deletion. This occurs when both "Set" and "Remove" are instructed.',
    steps: [
      'Locate the highlighted property in the metadata form.',
      'Change the action dropdown to either "Set" (to write a value) or "Remove" (to strip the tag).',
      'Choose "Keep" if you want to leave original camera data untouched.',
    ],
    proTip: 'Applying a researched camera profile automatically harmonizes field actions into a single consistent patch.',
  ),
  ErrorGuideItem(
    code: 'ERR_EXPORT_UNREADY',
    title: 'No Processed Copy Ready to Export',
    category: 'Storage',
    cause: 'There is no usable edited copy for the selected file, or incomplete verification still needs acknowledgment.',
    steps: [
      'Select the imported file and review your metadata changes.',
      'Choose Create edited copy and wait for processing to finish.',
      'Review any verification limitations. Export to Files becomes available only for an eligible copy.',
    ],
    proTip: 'Batch export also requires an eligible processed copy for each selected file. A failed integrity check blocks that copy.',
  ),
  ErrorGuideItem(
    code: 'ERR_PHOTOS_ACCESS',
    title: 'Photos Access Is Unavailable',
    category: 'System',
    cause: 'Photos authorization or access to the selected item is unavailable. Limited access may exclude that item, and cloud-backed originals may need a download.',
    steps: [
      'Open the iOS Settings app on your device.',
      'Scroll down to "Metadata Editor" (or navigate to Privacy & Security > Photos).',
      'Allow access to the selected items, or choose Full Library Access if you want to browse the whole library.',
      'Return to Metadata Editor and re-import your media.',
    ],
    proTip: 'Limited Photos access works for items you have authorized. Importing from Files does not require Photos access.',
  ),
  ErrorGuideItem(
    code: 'ERR_NAME_IN_USE',
    title: 'Filename already in use',
    category: 'Storage',
    cause: 'Another file took the planned name. Both the original and the existing file are safe.',
    steps: [
      'In Files, open On My iPhone → Metadata Editor → Processed Media.',
      'Check the file with the matching name. If you want to keep both, move or rename that file after confirming it is yours.',
      'Return and retry the affected file. To leave the existing file alone, skip the failed item and start a new edit with a different name.',
    ],
    proTip:
        'A retry keeps the same name and edits. Finished files stay finished.',
  ),
  ErrorGuideItem(
    code: 'ERR_WORKSPACE_OPEN',
    title: 'Project database unavailable',
    category: 'Storage',
    cause: 'The editor couldn’t open its private database during startup.',
    steps: [
      'Unlock your iPhone and tap Retry startup.',
      'If it happens again, close the app and open it once more.',
      'Contact support with this code and your app version.',
    ],
    proTip: 'Keep the app installed to preserve your local projects.',
  ),
  ErrorGuideItem(
    code: 'ERR_WORKSPACE_READ',
    title: 'Local projects unavailable',
    category: 'Storage',
    cause: 'The editor couldn’t finish reading local files or recovering your projects.',
    steps: [
      'Keep your existing projects and presets in place.',
      'Unlock your iPhone and tap Retry startup.',
      'If the issue persists, contact support with this code and your app version.',
    ],
    proTip: 'Avoid clearing projects or reinstalling during recovery.',
  ),
  ErrorGuideItem(
    code: 'ERR_STORAGE_FULL',
    title: 'Local Storage or File Access Unavailable',
    category: 'Storage',
    cause: 'The app could not read or save an app-owned file. Low disk space, unavailable file access, or a damaged local session record can cause this code; it does not always mean the disk is full.',
    steps: [
      'Review Settings > Local Projects & Copies before removing private working copies. Published Processed Media files and copies exported elsewhere remain unchanged.',
      'Open iOS Settings > General > iPhone Storage and free enough space for the original plus working and output copies.',
      'Keep the provider original. If the file is cloud-backed, make sure it has downloaded before importing again. Review the safe diagnostic stage if the error persists.',
    ],
    proTip: 'Clearing local projects removes private working and export staging files. Provider originals, published Files copies, and copies exported elsewhere remain unchanged.',
  ),
  ErrorGuideItem(
    code: 'ERR_UNSUPPORTED_MEDIA',
    title: 'Unsupported Container or Codec',
    category: 'System',
    cause: 'The file format, internal layout, or requested metadata operation is unsupported. A recognized extension alone does not establish support.',
    steps: [
      'Ensure media uses standard formats: JPEG, PNG, HEIC, MP4, or QuickTime MOV.',
      'Check the field support shown for the imported file; video fields differ from photo fields.',
      'Retry with a supported field on a separate copy. Keep the original; the app does not convert or re-encode media to bypass this error.',
    ],
    proTip: 'Share the error code and safe diagnostic stage if this repeats. Do not send private media, file names, or location data.',
  ),
];
