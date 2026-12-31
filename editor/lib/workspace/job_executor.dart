// Dart · job_executor.dart · confirmed media work only
import '../media_models.dart';
import '../metadata_patch.dart';

/// Separate from the reader so the legacy inspection bridge cannot
/// accidentally manufacture a receipt when processing is unavailable.
abstract interface class JobExecutor {
  Future<MediaSession> executePlan({
    required String sessionId,
    required String planId,
    required int attempt,
    required MetadataPatch patch,
    required String expectedName,
    required String sourceDigest,
    required bool automaticSave,
  });

  Future<MediaSession> verifyReceipt(String sessionId, String processingId);

  Future<MediaSession> reconnectOriginal({
    required String sessionId,
    required String sourceDigest,
    required String replacementId,
    required String expectedName,
  });
}
