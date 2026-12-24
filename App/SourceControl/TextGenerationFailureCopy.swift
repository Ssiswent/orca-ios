import Foundation
import OrcaCore

/// A failed AI generation in the user's language (commits/text-generation-failure-copy.ts). A code this version
/// doesn't know, or one missing a value, reads in the host's own words.
enum TextGenerationFailureCopy {
  static func text(_ failure: TextGenerationFailure) -> String {
    guard let copy = failure.code.flatMap(copy) else { return failure.message }
    var values: [String] = []
    for slot in copy.slots {
      guard let value = slot == "detail" ? failure.detail : failure.params[slot] else { return failure.message }
      values.append(value)
    }
    return String(format: copy.format, arguments: values)
  }

  private static func copy(_ code: String) -> (format: String, slots: [String])? {
    switch code {
    case "promptTooLargeForWindows":
      (
        String(
          localized: "sourceControl.textGenerationFailure.promptTooLargeForWindows",
          defaultValue: "%1$@ prompt is too large for the Windows command line. Stage fewer changes and try again."),
        ["label"]
      )
    case "promptTooLargeForArgument":
      (
        String(
          localized: "sourceControl.textGenerationFailure.promptTooLargeForArgument",
          defaultValue: "%1$@ prompt is too large to pass as a single command-line argument. Stage fewer changes and try again."),
        ["label"]
      )
    case "agentCouldNotStart":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentCouldNotStart",
          defaultValue: "%1$@ could not be started. Check the agent command in Settings and try again."),
        ["label"]
      )
    case "agentFailedToStart":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentFailedToStart",
          defaultValue: "%1$@ failed to start. Check the agent command in Settings and try again."),
        ["label"]
      )
    case "agentBinaryNotFound":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentBinaryNotFound",
          defaultValue: "%1$@ not found on PATH. Install %2$@ to use AI commit messages."),
        ["binary", "label"]
      )
    case "timedOut":
      (
        String(
          localized: "sourceControl.textGenerationFailure.timedOut",
          defaultValue: "Generation timed out after %1$@s."),
        ["seconds"]
      )
    case "outputTooLarge":
      (
        String(
          localized: "sourceControl.textGenerationFailure.outputTooLarge",
          defaultValue: "%1$@ CLI command produced too much output. Check the agent CLI configuration and try again."),
        ["label"]
      )
    case "windowsBatchUnsafeArguments":
      (
        String(
          localized: "sourceControl.textGenerationFailure.windowsBatchUnsafeArguments",
          defaultValue: "%1$@ runs through a Windows batch script that cannot take the multi-line prompt as an argument. Point Settings at the agent's executable, or use a custom command without {prompt} so Orca sends the prompt on stdin."),
        ["label"]
      )
    case "cliTerminated":
      (
        String(
          localized: "sourceControl.textGenerationFailure.cliTerminated",
          defaultValue: "%1$@ CLI command was terminated before exiting."),
        ["label"]
      )
    case "cliTerminatedWithDetail":
      (
        String(
          localized: "sourceControl.textGenerationFailure.cliTerminatedWithDetail",
          defaultValue: "%1$@ CLI command was terminated before exiting: %2$@"),
        ["label", "detail"]
      )
    case "cliFailed":
      (
        String(
          localized: "sourceControl.textGenerationFailure.cliFailed",
          defaultValue: "%1$@ CLI command failed with code %2$@."),
        ["label", "exitCode"]
      )
    case "cliFailedWithDetail":
      (
        String(
          localized: "sourceControl.textGenerationFailure.cliFailedWithDetail",
          defaultValue: "%1$@ CLI command failed with code %2$@: %3$@"),
        ["label", "exitCode", "detail"]
      )
    case "agentReportedError":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentReportedError",
          defaultValue: "%1$@ reported an error."),
        ["label"]
      )
    case "emptyCommitMessage":
      (
        String(
          localized: "sourceControl.textGenerationFailure.emptyCommitMessage",
          defaultValue: "%1$@ returned an empty message."),
        ["label"]
      )
    case "emptyCommitMessageWithDetail":
      (
        String(
          localized: "sourceControl.textGenerationFailure.emptyCommitMessageWithDetail",
          defaultValue: "%1$@ returned an empty message. CLI output: %2$@"),
        ["label", "detail"]
      )
    case "emptyPullRequestDetails":
      (
        String(
          localized: "sourceControl.textGenerationFailure.emptyPullRequestDetails",
          defaultValue: "%1$@ returned an empty details."),
        ["label"]
      )
    case "emptyPullRequestDetailsWithDetail":
      (
        String(
          localized: "sourceControl.textGenerationFailure.emptyPullRequestDetailsWithDetail",
          defaultValue: "%1$@ returned an empty details. CLI output: %2$@"),
        ["label", "detail"]
      )
    case "commitMessageUnparseable":
      (
        String(
          localized: "sourceControl.textGenerationFailure.commitMessageUnparseable",
          defaultValue: "Generated commit message could not be parsed."),
        []
      )
    case "pullRequestDetailsUnparseable":
      (
        String(
          localized: "sourceControl.textGenerationFailure.pullRequestDetailsUnparseable",
          defaultValue: "Generated pull request details could not be parsed."),
        []
      )
    case "stagedChangesReadFailed":
      (
        String(
          localized: "sourceControl.textGenerationFailure.stagedChangesReadFailed",
          defaultValue: "Failed to read staged changes."),
        []
      )
    case "noStagedChanges":
      (
        String(
          localized: "sourceControl.textGenerationFailure.noStagedChanges",
          defaultValue: "No staged changes to summarize."),
        []
      )
    case "noBranchChanges":
      (
        String(
          localized: "sourceControl.textGenerationFailure.noBranchChanges",
          defaultValue: "No branch changes to summarize."),
        []
      )
    case "commandTemplateEmptyCommitMessage":
      (
        String(
          localized: "sourceControl.textGenerationFailure.commandTemplateEmptyCommitMessage",
          defaultValue: "Command template is empty for commit messages."),
        []
      )
    case "commandTemplateEmptyPullRequest":
      (
        String(
          localized: "sourceControl.textGenerationFailure.commandTemplateEmptyPullRequest",
          defaultValue: "Command template is empty for pull request details."),
        []
      )
    case "sourceControlAgentUnsupported":
      (
        String(
          localized: "sourceControl.textGenerationFailure.sourceControlAgentUnsupported",
          defaultValue: "Choose a supported Source Control AI agent for this action in Settings -> Git -> Source Control AI. Supported agents: %1$@, or Custom command."),
        ["agents"]
      )
    case "sourceControlCustomCommandEmpty":
      (
        String(
          localized: "sourceControl.textGenerationFailure.sourceControlCustomCommandEmpty",
          defaultValue: "Custom command is empty. Add one in Settings -> Git -> Source Control AI."),
        []
      )
    case "agentCannotGenerateCommitMessage":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentCannotGenerateCommitMessage",
          defaultValue: "Agent \"%1$@\" does not support Source Control AI commit messages. Supported agents: %2$@, or Custom command."),
        ["agent", "agents"]
      )
    case "agentCannotGeneratePullRequest":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentCannotGeneratePullRequest",
          defaultValue: "Agent \"%1$@\" does not support Source Control AI pull request details. Supported agents: %2$@, or Custom command."),
        ["agent", "agents"]
      )
    case "noModelForAgent":
      (
        String(
          localized: "sourceControl.textGenerationFailure.noModelForAgent",
          defaultValue: "No model is available for %1$@."),
        ["label"]
      )
    case "planCustomCommandEmpty":
      (
        String(
          localized: "sourceControl.textGenerationFailure.planCustomCommandEmpty",
          defaultValue: "Custom command is empty. Add one in Settings → Git → AI Commit Messages."),
        []
      )
    case "planAgentUnsupported":
      (
        String(
          localized: "sourceControl.textGenerationFailure.planAgentUnsupported",
          defaultValue: "Agent \"%1$@\" does not support AI commit messages."),
        ["agent"]
      )
    case "planModelUnavailable":
      (
        String(
          localized: "sourceControl.textGenerationFailure.planModelUnavailable",
          defaultValue: "Model \"%1$@\" is not available for %2$@."),
        ["model", "label"]
      )
    case "planModelWithoutThinking":
      (
        String(
          localized: "sourceControl.textGenerationFailure.planModelWithoutThinking",
          defaultValue: "Model \"%1$@\" does not support a thinking effort level."),
        ["model"]
      )
    case "planThinkingLevelInvalid":
      (
        String(
          localized: "sourceControl.textGenerationFailure.planThinkingLevelInvalid",
          defaultValue: "Thinking level \"%1$@\" is not valid for %2$@."),
        ["level", "model"]
      )
    case "openCodeInvalidEvents":
      (
        String(
          localized: "sourceControl.textGenerationFailure.openCodeInvalidEvents",
          defaultValue: "OpenCode returned invalid JSON events."),
        []
      )
    case "antigravityInvalidEvents":
      (
        String(
          localized: "sourceControl.textGenerationFailure.antigravityInvalidEvents",
          defaultValue: "Antigravity returned invalid JSON events."),
        []
      )
    case "antigravityInvalidResult":
      (
        String(
          localized: "sourceControl.textGenerationFailure.antigravityInvalidResult",
          defaultValue: "Antigravity returned an invalid result."),
        []
      )
    case "antigravityNoFinalResult":
      (
        String(
          localized: "sourceControl.textGenerationFailure.antigravityNoFinalResult",
          defaultValue: "Antigravity returned no final result."),
        []
      )
    case "kimiUnreadableOutput":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiUnreadableOutput",
          defaultValue: "Kimi returned output Orca couldn't read. Try again."),
        []
      )
    case "kimiSessionOccupied":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiSessionOccupied",
          defaultValue: "Kimi couldn't use this session because it is active in another client. Stop the session there or exit that client, then try again."),
        []
      )
    case "kimiInterrupted":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiInterrupted",
          defaultValue: "Kimi was interrupted before it finished generating text. Try again."),
        []
      )
    case "kimiFailed":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiFailed",
          defaultValue: "Kimi couldn't finish generating text. Open Kimi on the execution host to check the failure before retrying."),
        []
      )
    case "kimiAgentOptionsConflict":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiAgentOptionsConflict",
          defaultValue: "Kimi received conflicting or repeated agent options. Keep a single --agent or --agent-file option in the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiOptionRejected":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiOptionRejected",
          defaultValue: "Kimi rejected an option or argument. Correct the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiSessionNotFound":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiSessionNotFound",
          defaultValue: "Kimi couldn't find the requested session. Use an existing session or start a new one."),
        []
      )
    case "kimiSessionOtherDirectory":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiSessionOtherDirectory",
          defaultValue: "This Kimi session belongs to another directory. Resume it there or use a session created for this workspace."),
        []
      )
    case "kimiCredentialVariableMissing":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiCredentialVariableMissing",
          defaultValue: "Kimi is missing a configured credential environment variable. Set it on the execution host before retrying."),
        []
      )
    case "kimiCredentialsRequired":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiCredentialsRequired",
          defaultValue: "Kimi needs provider credentials. Open Kimi on the execution host to configure a provider or sign in, then retry."),
        []
      )
    case "kimiModelMissing":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiModelMissing",
          defaultValue: "Kimi has no usable model configured. Open Kimi on the execution host to configure or select a model, then retry."),
        []
      )
    case "kimiPromptHookBlocked":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiPromptHookBlocked",
          defaultValue: "A Kimi prompt hook blocked the request or the turn couldn't start. Review Kimi hooks and configuration before retrying."),
        []
      )
    case "kimiCancelled":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiCancelled",
          defaultValue: "Kimi cancelled the request before it finished generating text. Try again."),
        []
      )
    case "kimiEmptyPrompt":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiEmptyPrompt",
          defaultValue: "Kimi received an empty prompt. Correct that input in the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiEmptyModel":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiEmptyModel",
          defaultValue: "Kimi received an empty model. Correct that input in the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiEmptyAgent":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiEmptyAgent",
          defaultValue: "Kimi received an empty agent. Correct that input in the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiEmptyAgentFilePath":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiEmptyAgentFilePath",
          defaultValue: "Kimi received an empty agent file path. Correct that input in the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiOutputFormatInvalid":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiOutputFormatInvalid",
          defaultValue: "Kimi output format requires prompt mode and a supported text or stream-json value. Correct the generation recipe or CLI arguments before retrying."),
        []
      )
    case "kimiSessionIdRequired":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiSessionIdRequired",
          defaultValue: "Kimi needs a session id to resume in prompt mode. Correct the generation recipe or CLI arguments, then retry."),
        []
      )
    case "kimiConflictingOptions":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiConflictingOptions",
          defaultValue: "Kimi received conflicting options: %1$@ with %2$@. Correct the generation recipe or CLI arguments before retrying."),
        ["option", "otherOption"]
      )
    case "kimiContinueSessionConflict":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiContinueSessionConflict",
          defaultValue: "Kimi received conflicting options: --continue, --session. Correct the generation recipe or CLI arguments before retrying."),
        []
      )
    case "kimiAgentChangeOnResume":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiAgentChangeOnResume",
          defaultValue: "Kimi cannot change the agent when resuming a session. Remove the agent override or start a new session in the generation recipe or CLI arguments."),
        []
      )
    case "kimiResponseBlocked":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiResponseBlocked",
          defaultValue: "Kimi could not return a response because it was blocked. Revise the prompt or model configuration before retrying."),
        []
      )
    case "kimiAuthFailed":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiAuthFailed",
          defaultValue: "Kimi could not authenticate. Sign in or correct provider credentials on the execution host, then retry."),
        []
      )
    case "kimiConnectionFailed":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiConnectionFailed",
          defaultValue: "Kimi could not connect to its provider. Check the network on the execution host, then retry."),
        []
      )
    case "kimiProviderLimited":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiProviderLimited",
          defaultValue: "Kimi reached a provider limit or the provider is busy. Wait before retrying or reduce request frequency."),
        []
      )
    case "kimiContextOverflow":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiContextOverflow",
          defaultValue: "Kimi ran out of context. Shorten the prompt or start a new session, then retry."),
        []
      )
    case "kimiConfigInvalid":
      (
        String(
          localized: "sourceControl.textGenerationFailure.kimiConfigInvalid",
          defaultValue: "Kimi has invalid configuration. Check the model and provider configuration on the execution host before retrying."),
        []
      )
    case "agentAccountPrepareFailed":
      (
        String(
          localized: "sourceControl.textGenerationFailure.agentAccountPrepareFailed",
          defaultValue: "Failed to prepare the selected agent account for commit message generation."),
        []
      )
    default: nil
    }
  }
}
