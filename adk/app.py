"""Chainlit front end hosting the ADK agent.

Login is handled by an external IdP (Auth0) via Chainlit's generic OIDC provider -- this
only establishes *identity* (no data access). To query a resource, the user clicks a
"Connect <resource>" link (a separate delegated-OAuth flow handled by the token-gateway).
The agent then fetches that user's access token from the gateway per request.
"""

import chainlit as cl
from google.adk.runners import Runner
from google.adk.sessions import InMemorySessionService
from google.genai import types

from analytics_agent import gateway_client
from analytics_agent.agent import RESOURCES, root_agent

APP_NAME = "analytics_agent"
_session_service = InMemorySessionService()
_runner = Runner(agent=root_agent, app_name=APP_NAME, session_service=_session_service)


@cl.oauth_callback
def oauth_callback(provider_id: str, token: str, raw_user_data: dict, default_user: cl.User, id_token: str | None = None) -> cl.User:
    """Capture identity from the app IdP (Auth0). No data token here."""
    uid = raw_user_data.get("sub") or default_user.identifier
    default_user.identifier = uid
    default_user.metadata["email"] = raw_user_data.get("email") or uid
    return default_user


@cl.on_chat_start
async def on_chat_start():
    user: cl.User = cl.user_session.get("user")
    uid = user.identifier
    email = user.metadata.get("email", uid)

    session_id = cl.context.session.id
    await _session_service.create_session(
        app_name=APP_NAME, user_id=uid, session_id=session_id, state={"user_email": email}
    )
    cl.user_session.set("adk_user_id", uid)
    cl.user_session.set("adk_session_id", session_id)

    connected = [r for r in RESOURCES if gateway_client.get_token(r, uid) is not None]
    unconnected = [r for r in RESOURCES if r not in connected]

    if unconnected:
        links = "\n".join(f"- [Connect **{r}**]({gateway_client.connect_url(r, uid)})" for r in unconnected)
        content = (
            f"Signed in as **{email}**.\n\nTo query data, connect your account(s) "
            f"(opens a consent screen, one-time):\n{links}\n\nThen ask your question."
        )
    else:
        content = f"Signed in as **{email}**. All resources connected — ask away."

    # Disconnect is agent-only (SA-authenticated), so it runs server-side via an action button,
    # not a browser link like Connect.
    actions = [
        cl.Action(name="disconnect", payload={"resource": r}, label=f"Disconnect {r}")
        for r in connected
    ]
    await cl.Message(content=content, actions=actions).send()


@cl.action_callback("disconnect")
async def on_disconnect(action: cl.Action):
    uid = cl.user_session.get("adk_user_id")
    resource = action.payload.get("resource")
    ok = gateway_client.disconnect(resource, uid)
    await action.remove()
    msg = (
        f"Disconnected **{resource}** — token revoked. Reload the chat to reconnect."
        if ok else f"Couldn't disconnect **{resource}**; try again."
    )
    await cl.Message(content=msg).send()


@cl.on_message
async def on_message(message: cl.Message):
    uid = cl.user_session.get("adk_user_id")
    session_id = cl.user_session.get("adk_session_id")
    new_message = types.Content(role="user", parts=[types.Part(text=message.content)])
    out = cl.Message(content="")
    async for event in _runner.run_async(user_id=uid, session_id=session_id, new_message=new_message):
        if event.content and event.content.parts:
            for part in event.content.parts:
                if getattr(part, "text", None):
                    await out.stream_token(part.text)
    await out.send()
