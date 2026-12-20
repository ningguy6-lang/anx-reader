import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/ai/ai_request_failure.dart';

String aiRequestError(L10n labels, Object error) {
  final failure = AiRequestFailure.classify(error);
  final message = switch (failure.problem) {
    AiProblem.address => labels.aiBadAddress,
    AiProblem.authentication => labels.aiBadKey,
    AiProblem.access => labels.aiAccessDenied,
    AiProblem.model => labels.aiBadModel,
    AiProblem.credit => labels.aiCreditLimit,
    AiProblem.rate => labels.aiRateLimit,
    AiProblem.parameters => labels.aiBadParameters,
    AiProblem.server => labels.aiServerError,
    AiProblem.timeout => labels.connectionTimeout,
    AiProblem.network => labels.aiNetworkError,
    AiProblem.reply => labels.aiInvalidReply,
    AiProblem.budget => labels.aiRequestBudget,
    AiProblem.unavailable => labels.aiRequestFailed,
    AiProblem.discovery => labels.aiDiscoveryUnavailable,
  };
  return failure.details.isEmpty ? message : '$message\n${failure.details}';
}
