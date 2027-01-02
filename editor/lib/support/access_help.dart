// Dart · access_help.dart · Flutter
import 'package:flutter/cupertino.dart';

typedef AccessHelp = ({
  String code,
  String title,
  String detail,
  IconData icon,
});

AccessHelp accessHelp(String? reason) {
  final (code, title, detail, icon) = switch (reason) {
    'invalid' || 'invalid_key' => (
      'LIC-01',
      'Check your key',
      'This key is not active for Metadata Editor. Copy the key from your Zlarp purchase and try again.',
      CupertinoIcons.lock,
    ),
    'not_entitled' || 'inactive' || 'license_not_active' => (
      'LIC-02',
      'Subscription inactive',
      'Check your subscription on Zlarp. After renewal, restore access with the same key.',
      CupertinoIcons.person_crop_circle,
    ),
    'device_limit' => (
      'LIC-03',
      'Device limit reached',
      'Use Reset devices on your Zlarp key page to free a device. Then restore your license.',
      CupertinoIcons.device_phone_portrait,
    ),
    'unavailable' => (
      'LIC-04',
      'App unavailable',
      'Zlarp has paused activation for this app. Contact support for availability.',
      CupertinoIcons.exclamationmark_circle,
    ),
    'expired' => (
      'LIC-05',
      'Verification due',
      'The last verification has expired. Connect to the internet and restore your license.',
      CupertinoIcons.clock,
    ),
    'revoked' => (
      'LIC-06',
      'Access revoked',
      'Check your Zlarp account or contact support about this license.',
      CupertinoIcons.lock,
    ),
    'clock_changed' => (
      'LIC-07',
      'Check date and time',
      'Use Set Automatically in iPhone Date & Time, then verify again.',
      CupertinoIcons.clock,
    ),
    'bad_token' => (
      'LIC-08',
      'Invalid verification token',
      'The service returned a license token this app could not validate. Check for an update or contact support.',
      CupertinoIcons.shield_slash,
    ),
    'verification_failed' => (
      'LIC-09',
      'Couldn’t verify the reply',
      'The service reply didn’t pass verification. Retry once or contact support.',
      CupertinoIcons.shield,
    ),
    'version_required' || 'incompatible' => (
      'APP-02',
      'Update required',
      'Open the official Zlarp update page and check for a compatible build.',
      CupertinoIcons.arrow_down_circle,
    ),
    'bad_request' => (
      'LIC-10',
      'Request not accepted',
      'Confirm your key and app version. If the request fails again, contact support.',
      CupertinoIcons.exclamationmark_circle,
    ),
    'verification_in_progress' => (
      'LIC-11',
      'Verification in progress',
      'Finish the current check, then try again.',
      CupertinoIcons.clock,
    ),
    'not_configured' => (
      'LIC-12',
      'Activation unavailable',
      'The store is not accepting activations yet. Contact support.',
      CupertinoIcons.lock,
    ),
    'rate_limited' => (
      'NET-01',
      'Try again shortly',
      'There have been several activation attempts. Wait before trying again.',
      CupertinoIcons.timer,
    ),
    'connection_required' || 'offline' || 'network' => (
      'NET-02',
      'You’re offline',
      'Reconnect to the internet to verify your license. Your work stays on this phone.',
      CupertinoIcons.wifi_slash,
    ),
    'temporarily_unavailable' || 'try_again' => (
      'NET-03',
      'Service unavailable',
      'The license service is temporarily unavailable. Wait and retry or contact support.',
      CupertinoIcons.cloud,
    ),
    'verification_timeout' => (
      'APP-06',
      'Verification timed out',
      'The app couldn’t finish checking your license. Try again to continue.',
      CupertinoIcons.clock,
    ),
    'timeout' => (
      'NET-04',
      'Connection timed out',
      'The service took too long to reply. Check your connection and retry.',
      CupertinoIcons.clock,
    ),
    'protected_data' => (
      'STO-01',
      'Unlock your iPhone',
      'Unlock this iPhone, return here and restore your license.',
      CupertinoIcons.lock_open,
    ),
    'installation_identity' => (
      'APP-03',
      'Check installation',
      'This installation cannot access secure storage. Check the signing setup before reinstalling.',
      CupertinoIcons.device_phone_portrait,
    ),
    'secure_storage_unavailable' || 'storage' => (
      'STO-02',
      'Secure storage unavailable',
      'Unlock your iPhone and retry. Keep the app installed while troubleshooting.',
      CupertinoIcons.lock,
    ),
    'activation_required' || 'missing_key' || null => (
      '',
      'Activate Metadata Editor',
      'Enter the license key from your Zlarp purchase.',
      CupertinoIcons.lock,
    ),
    _ => (
      'APP-01',
      'Unable to verify access',
      'Check that you have the current app. Retry or contact support with this code.',
      CupertinoIcons.exclamationmark_circle,
    ),
  };
  return (code: code, title: title, detail: detail, icon: icon);
}
