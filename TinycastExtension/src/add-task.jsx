import { Action, ActionPanel, Form, Icon, Toast, open, popToRoot, showHUD, showToast } from "@raycast/api";
import { useEffect, useState } from "react";

// Rover's endpoint (Rover/Sync/TaskInbox.swift): loopback only, and only while Rover is open.
const ROVER = "http://127.0.0.1:51735";
const HEADERS = { "X-Rover-Client": "tinycast", "Content-Type": "application/json" };
const DEFAULT_SERVICE = "jira";
const DEFAULT_JIRA_PROJECT = "IT";

class RoverClosed extends Error {
  constructor() {
    super("Rover isn't open.");
  }
}

async function rover(path, init = {}) {
  let response;
  try {
    response = await fetch(ROVER + path, { ...init, headers: HEADERS });
  } catch {
    throw new RoverClosed();
  }
  const json = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(json.error || `Rover answered ${response.status}.`);
  return json;
}

// Jira targets are named "Project name (KEY)", so the default project is found by its key.
function defaultTarget(source) {
  const targets = source?.targets ?? [];
  if (source?.id === "jira") {
    const project = targets.find((target) => target.name.endsWith(`(${DEFAULT_JIRA_PROJECT})`));
    if (project) return project.id;
  }
  return targets[0]?.id;
}

export default function AddRoverTask(props) {
  const [sources, setSources] = useState();
  const [problem, setProblem] = useState();
  const [service, setService] = useState(DEFAULT_SERVICE);
  const [chosen, setChosen] = useState({});
  const [title, setTitle] = useState(props.launchContext?.title ?? props.fallbackText ?? "");
  const [titleError, setTitleError] = useState();
  const [saving, setSaving] = useState(false);

  async function load() {
    setProblem(undefined);
    try {
      const { sources } = await rover("/v1/targets");
      setSources(sources);
      setChosen(Object.fromEntries(sources.map((source) => [source.id, defaultTarget(source)])));
    } catch (error) {
      setSources([]);
      setProblem(error);
    }
  }

  useEffect(() => {
    load();
  }, []);

  async function openRover() {
    await open("/Applications/Rover.app");
    setSources(undefined);
    setTimeout(load, 2000);
  }

  const source = sources?.find((candidate) => candidate.id === service);
  const target = chosen[service];

  async function submit() {
    if (!title.trim()) return setTitleError("Type what the task is");
    if (!source || !target) return;
    setSaving(true);
    const toast = await showToast({ style: Toast.Style.Animated, title: `Adding to ${source.name}…` });
    try {
      const created = await rover("/v1/tasks", {
        method: "POST",
        body: JSON.stringify({ source: service, target, title }),
      });
      toast.hide();
      await showHUD(`Added to ${created.service}${created.reference ? ` · ${created.reference}` : ""}`);
      await popToRoot({ clearSearchBar: true });
    } catch (error) {
      toast.style = Toast.Style.Failure;
      toast.title = error instanceof RoverClosed ? "Rover isn't open" : "Not added";
      toast.message = error instanceof RoverClosed ? "Open Rover and try again." : error.message;
      setSaving(false);
    }
  }

  return (
    <Form
      isLoading={sources === undefined || saving}
      actions={
        <ActionPanel>
          <Action.SubmitForm title="Add Task" icon={Icon.Plus} onSubmit={submit} />
          {problem instanceof RoverClosed ? <Action title="Open Rover" icon={Icon.AppWindow} onAction={openRover} /> : null}
          <Action title="Reload Projects and Lists" icon={Icon.ArrowClockwise} onAction={load} />
        </ActionPanel>
      }
    >
      <Form.TextField
        id="title"
        title="Task"
        placeholder="What needs doing"
        autoFocus
        value={title}
        error={titleError}
        onChange={(value) => {
          setTitle(value);
          if (titleError && value.trim()) setTitleError(undefined);
        }}
      />
      <Form.Dropdown id="service" title="Service" value={service} onChange={setService}>
        <Form.Dropdown.Item value="jira" title="Jira" icon={Icon.Layers} />
        <Form.Dropdown.Item value="slack" title="Slack Lists" icon={Icon.Hashtag} />
        <Form.Dropdown.Item value="reminders" title="Apple Reminders" icon={Icon.CheckList} />
      </Form.Dropdown>
      {source?.targets?.length ? (
        <Form.Dropdown
          id="target"
          title={source.noun === "project" ? "Project" : "List"}
          value={target}
          onChange={(value) => setChosen((current) => ({ ...current, [service]: value }))}
        >
          {source.targets.map((option) => (
            <Form.Dropdown.Item key={option.id} value={option.id} title={option.name} />
          ))}
        </Form.Dropdown>
      ) : null}
      {problem ? (
        <Form.Description
          title="Rover"
          text={problem instanceof RoverClosed ? "Rover isn't open. Open it (⌘K › Open Rover) and try again." : problem.message}
        />
      ) : source && !source.targets?.length ? (
        <Form.Description title={source.name} text={source.error ?? `There's nowhere Rover can create a task in ${source.name}.`} />
      ) : null}
    </Form>
  );
}
