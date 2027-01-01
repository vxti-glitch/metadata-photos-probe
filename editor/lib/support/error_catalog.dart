// Dart · error_catalog.dart · Flutter · customer-facing symptoms and recovery steps
part of '../settings_screen.dart';

class ErrorGuideItem {
  const ErrorGuideItem({
    required this.code,
    required this.title,
    this.previousTitle,
    required this.category,
    required this.cause,
    required this.steps,
    required this.proTip,
  });

  final String code;
  final String title;
  final String? previousTitle;
  final String category;
  final String cause;
  final List<String> steps;
  final String proTip;
}

const List<ErrorGuideItem> kErrorGuideCatalog = [
  ErrorGuideItem(
    code: 'ERR_DATE_FMT',
    title: 'Date or time not recognized',
    previousTitle: 'Invalid Date or Timestamp Format',
    category: 'Dates',
    cause: 'The date is incomplete or uses a format this file can’t store.',
    steps: [
      'Use Set date & time to choose a valid date and time.',
      'For manual photo dates, use 24-hour time with two digits for the month, day, hour, minute and second. Example 2026:10:10 14:30:00.',
      'For manual video dates, include the time zone. Example 2026-10-10T14:30:00-04:00.',
    ],
    proTip: 'Choose Keep original to preserve existing dates. Review the dates before creating the copy.',
  ),
  ErrorGuideItem(
    code: 'ERR_GPS_BOUNDS',
    title: 'Coordinates out of range',
    previousTitle: 'Coordinates Out of Range',
    category: 'Location',
    cause: 'Latitude must be between −90 and 90. Longitude must be between −180 and 180.',
    steps: [
      'Enter coordinates in pure decimal degrees (e.g. 37.7749 and -122.4194).',
      'Omit degree symbols (°), minutes (\'), seconds ("), and cardinal direction letters (N, S, E, W).',
      'Use a negative sign (-) to represent South latitudes or West longitudes.',
    ],
    proTip: 'In Location, tap Choose on map to place a pin. Check both coordinates before creating a copy.',
  ),
  ErrorGuideItem(
    code: 'ERR_MEDIA_INTEGRITY',
    title: 'A copy failed verification',
    previousTitle: 'Media or Metadata Integrity Check Failed',
    category: 'Integrity',
    cause: 'A required check failed. The editor could not confirm your changes or that the original media stayed intact in the copy.',
    steps: [
      'Open Details to see which checks failed. Keep the original.',
      'Try one supported field at a time on the original file.',
      'If the problem repeats, contact support with the error code. Leave out private media and locations.',
    ],
    proTip: 'If the editor offers Review checks, read the limits before deciding whether to export. A failed required check blocks export.',
  ),
  ErrorGuideItem(
    code: 'ERR_PROCESSING',
    title: 'Processing could not finish',
    previousTitle: 'Processing Could Not Complete',
    category: 'Processing',
    cause: 'The editor could not finish the change or reopen a working copy. The imported original stays unchanged.',
    steps: [
      'Retry startup if the message asks you to refresh local history.',
      'Re-import the original and try one supported metadata change.',
      'If the error repeats, share the error code and safe diagnostic stage without sharing private media or location data.',
    ],
    proTip: 'After cancellation, wait for the editor to check local history before trying to export again.',
  ),
  ErrorGuideItem(
    code: 'ERR_FIELD_CONFLICT',
    title: 'Conflicting edits to one field',
    previousTitle: 'Conflicting Set & Remove Directives',
    category: 'System',
    cause: 'The same field is marked for both an update and removal.',
    steps: [
      'Open Manual editing and find the highlighted field.',
      'Choose Set to enter a new value or Remove to clear the value.',
      'Choose Keep to retain the original value.',
    ],
    proTip:
        'Check the field again after you apply a camera profile or a preset.',
  ),
  ErrorGuideItem(
    code: 'ERR_EXPORT_UNREADY',
    title: 'No copy ready to export',
    previousTitle: 'No Processed Copy Ready to Export',
    category: 'Storage',
    cause: 'The copy still needs processing or a review of its checks.',
    steps: [
      'Select the file and tap Review changes.',
      'Choose Create edited copy and wait for processing to finish.',
      'If Review checks appears, read the limits and decide whether to accept them.',
    ],
    proTip: 'In a batch, check the status of each file. A failed required check blocks export of that file.',
  ),
  ErrorGuideItem(
    code: 'ERR_PHOTOS_ACCESS',
    title: 'Photos access unavailable',
    previousTitle: 'Photos Access Is Unavailable',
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
    title: 'Storage or file access unavailable',
    previousTitle: 'Local Storage or File Access Unavailable',
    category: 'Storage',
    cause: 'The editor could not read or save a file. Storage space, file access and damaged local history can all cause this.',
    steps: [
      'Check Settings → Local projects before removing any working copies.',
      'Check iPhone Storage in Settings → General. Leave room for the original, working and edited copies.',
      'Keep the original. For a file in cloud storage, let it finish downloading before you try again.',
    ],
    proTip: 'Clearing projects removes local working files. Copies already saved to Processed Media or exported elsewhere stay in place.',
  ),
  ErrorGuideItem(
    code: 'ERR_UNSUPPORTED_MEDIA',
    title: 'Unsupported format or edit',
    previousTitle: 'Unsupported Container or Codec',
    category: 'System',
    cause: 'The file format, internal layout, or requested metadata operation is unsupported. A recognized extension alone does not establish support.',
    steps: [
      'Choose a JPEG, PNG, HEIC, supported HEIF, MP4 or MOV file.',
      'Check the fields available for this file. Videos and photos support different edits.',
      'Try one supported field on a separate copy. The editor keeps the original format.',
    ],
    proTip: 'Share the error code and safe diagnostic stage if this repeats. Do not send private media, file names, or location data.',
  ),
];
