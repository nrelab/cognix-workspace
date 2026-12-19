import CognixAPI from "cognix-agent-sdk"
import type { ArtifactItem, RunItem } from "cognix-agent-sdk/resources/agent/runs"
import type { AgentConfigSnapshot } from "cognix-agent-sdk/resources/agent/agent"
import { prisma } from "@/lib/prisma"
import { cognixRateLimiter } from "@/lib/rate-limiter"

// Re-export SDK types so consumers don't need to import from the SDK directly.
export type { ArtifactItem }

async function getApiKey(options: { userId?: string | null; workspaceId?: string } = {}): Promise<string> {
  let apiKey: string | undefined
  if (options.workspaceId) {
    const setting = await prisma.setting.findUnique({
      where: { workspaceId_key: { workspaceId: options.workspaceId, key: "cognix_api_key" } },
    })
    apiKey = setting?.value
  } else if (options.userId) {
    const membership = await prisma.workspaceMember.findFirst({
      where: { userId: options.userId },
      select: { workspaceId: true },
      orderBy: { createdAt: "desc" },
    })
    if (membership?.workspaceId) {
      const setting = await prisma.setting.findUnique({
        where: { workspaceId_key: { workspaceId: membership.workspaceId, key: "cognix_api_key" } },
      })
      apiKey = setting?.value
    }
  }
  apiKey = apiKey || process.env.COGNIX_API_KEY
  if (!apiKey) {
    throw new Error("Cognix API key is not configured. Set it in Settings or via the COGNIX_API_KEY environment variable.")
  }
  return apiKey
}

function getCognixClient(apiKey: string): CognixAPI {
  // The SDK default base URL is https://app.cognix.khulnasoft.com/api/v1.
  // COGNIX_API_URL is the root (e.g. https://app.cognix.khulnasoft.com), so append /api/v1.
  const baseURL = process.env.COGNIX_API_URL
    ? `${process.env.COGNIX_API_URL.replace(/\/+$/, "")}/api/v1`
    : undefined

  return new CognixAPI({
    apiKey,
    ...(baseURL ? { baseURL } : {}),
    maxRetries: 3,
  })
}

interface RunAgentOptions {
  prompt: string
  environmentId?: string
  userId?: string | null
  workspaceId?: string
}

export interface TaskStatus {
  taskId: string
  state: "pending" | "running" | "completed" | "failed"
  title?: string
  sessionLink?: string
  statusMessage?: string
  conversationId?: string
  artifacts?: ArtifactItem[]
}

function mapRunState(state: RunItem["state"]): TaskStatus["state"] {
  switch (state) {
    case "INPROGRESS":
    case "CLAIMED":
      return "running"
    case "PENDING":
    case "QUEUED":
      return "pending"
    case "SUCCEEDED":
      return "completed"
    case "FAILED":
    case "CANCELLED":
      return "failed"
    default:
      return "pending"
  }
}

function mapRunItemToTaskStatus(data: RunItem): TaskStatus {
  return {
    taskId: data.run_id || data.task_id,
    state: mapRunState(data.state),
    title: data.title,
    sessionLink: data.session_link,
    statusMessage: data.status_message?.message,
    conversationId: data.conversation_id,
    artifacts: data.artifacts,
  }
}

export async function runAgent(options: RunAgentOptions): Promise<string> {
  const apiKey = await getApiKey({ userId: options.userId, workspaceId: options.workspaceId })
  console.log("[cognix-client] API key present:", !!apiKey, "length:", apiKey?.length)

  const client = getCognixClient(apiKey)

  const config: AgentConfigSnapshot = {}
  if (options.environmentId) config.environment_id = options.environmentId

  console.log("[cognix-client] Request:", { prompt: options.prompt?.substring(0, 100) + "...", config })

  const response = await cognixRateLimiter.enqueue(() =>
    client.agent.run({
      prompt: options.prompt,
      ...(Object.keys(config).length > 0 ? { config } : {}),
    })
  )

  console.log("[cognix-client] runAgent response:", response)
  // The API may return run_id or the deprecated task_id depending on version.
  return response.run_id || response.task_id
}

export async function getTaskStatus(
  taskId: string,
  userId?: string | null,
  workspaceId?: string
): Promise<TaskStatus> {
  const apiKey = await getApiKey({ userId, workspaceId })
  const client = getCognixClient(apiKey)

  return retrieveTaskStatus(client, taskId)
}

async function retrieveTaskStatus(client: CognixAPI, taskId: string): Promise<TaskStatus> {
  const data = await cognixRateLimiter.enqueue(() => client.agent.runs.retrieve(taskId))
  console.log("[cognix-client] getTaskStatus response:", JSON.stringify(data, null, 2))

  return mapRunItemToTaskStatus(data)
}

export async function pollForCompletion(
  taskId: string,
  options: { maxAttempts?: number; intervalMs?: number; userId?: string | null; workspaceId?: string } = {}
): Promise<TaskStatus> {
  const { maxAttempts = 60, intervalMs = 10000, userId, workspaceId } = options

  // Resolve API key and client once for the entire polling loop.
  const apiKey = await getApiKey({ userId, workspaceId })
  const client = getCognixClient(apiKey)

  for (let attempt = 0; attempt < maxAttempts; attempt++) {
    const status = await retrieveTaskStatus(client, taskId)
    console.log(`[cognix-client] Poll attempt ${attempt + 1}: state=${status.state}`)

    if (status.state === "completed" || status.state === "failed") {
      return status
    }

    // Add jitter (±20%) to prevent synchronized polling across concurrent agents
    const jitter = intervalMs * (0.8 + Math.random() * 0.4)
    await new Promise((resolve) => setTimeout(resolve, jitter))
  }

  throw new Error(`Task ${taskId} did not complete within timeout`)
}
