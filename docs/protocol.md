---
title: Inter-Process Communication (IPC) Protocols
documentclass: report
mainfont: Noto Sans CJK JP
sansfont: Noto Sans CJK JP
monofont: Noto Sans Mono CJK JP
---

Feel free to make yourself a nice PDF of this. You'll need pandoc, XeLaTeX (usually via TeX Live on not-Windows, or MiKTeX on Windows), and the Noto CJK fonts.

pandoc -f markdown -t pdf --pdf-engine xelatex -o protocol.pdf protocol.md

It even gets 直 right! (If your definition of "right" is the Chinese style, you can change the font from `JP` to either `SC` or `TC` and it'll do what you want.)

------------------------------

# The stuff that gets used everywhere

## Basics

- There are 8 bits in a byte; that is, we use octets.
- The least significant byte of a multi-byte value comes first; that is, we use little endian.
- Bit 0 is the least significant bit.
- All fields as denoted are tightly packed; that is, there is no padding, unless padding fields are explicitly provided.
- We send a reliable ordered sequence of datagrams. Because some of the most important streaming transports don't care about datagram framing, we have a layer to handle this.
- There are "servers" which do special things, and "clients" which tell servers to do things. You can think of servers as workers, and clients as managers.
- We are conservative in what we send, but also conservative in what we accept. Basically, if the other end fucks up, you close the connection. There is no point in trying to interpret garbage.


## Types

The notation is based on Zig syntax, which is similar to languages like Hare and Rust.

| Type     | Description |
|----------|-------------|
| `u8`     | unsigned 8-bit integer |
| `i8`     | signed 8-bit integer |
| `u16le`  | unsigned 16-bit integer |
| `u32le`  | unsigned 32-bit integer |
| `u64le`  | unsigned 64-bit integer |
| `i16le`  | signed 16-bit integer |
| `i32le`  | signed 32-bit integer |
| `i64le`  | signed 64-bit integer |
| `f16le`  | 16-bit IEEE floating point number |
| `f32le`  | 32-bit IEEE floating point number |
| `f64le`  | 64-bit IEEE floating point number |
| `[N]T`   | an `N`-element array of `T` |
| `[_]T`   | the rest of this is an array of `T` |

Strings are UTF-8 but will be denoted as a `u8` array .

## Field definition syntax

Fields are written like so:

name **:** type **,**

where `name` is the name of the field to use, and `type` is a valid type.

If a constant value is needed, it will be denoted like

name **:** type **=** value **,**

where `value` is the value to use in Zig syntax.

For example, this is the specification of a chunk inside a Portable Network Graphics (PNG) image file:

```
  length: u32le,
  tag: [4]u8,
  body: [length]u8,
  crc: u32le,
```

and this is the format of the `IHDR` chunk:

```
  width: u32le,
  height: u32le,
  bit_depth: u8,               // one of 1,2,4,8,16
  color_type: u8,              // one of 0,2,3,4,6
  compression_method: u8 = 0,
  filter_method: u8 = 0,
  interlace_method: u8,        // one of 0,1
```

## Datagram framing layer for reliable ordered streams

When using things like standard I/O (stdin, stdout), TCP, pipes, or even dumping stuff into a file and reading it back later, messages need to be framed first.

Messages are framed like so:

```
  frame_length: u16le,
  frame_body: [frame_length]u8,
```

Frames can have a payload of up to a maximum of $2^{16}-1 = 65,535$ bytes. This includes the 2 bytes that denote the message type.

If you need to design a message that can exceed the maximum frame size, design it so it can be cut up into multiple messages.

However, all messages MUST be designed so that they can still work when the maximum frame size is $2^{8}-1 = 255$ bytes. We might want to use unfragmented UDP in the future, and 255 is small enough to always fit in a single fragment. (Also, 255 fits in an 8-bit unsigned integer.)

But with the protocol as defined here, the limit is 65,535 bytes.

## Common message format

Each message is of the following form:

```
  type: u16le,
  body: [_]u8,
```

Each message type belongs to a type group, and is further indexed by a subtype of that type group.

The bits that make up `type` are:

| Range  | Size | Description |
|-------:|-----:|-------------|
| 15.. 9 |    7 | Type group  |
|      8 |    1 | Constant 1  |
|      7 |    1 | Direction   |
|  6.. 1 |    6 | Subtype     |
|      0 |    1 | Constant 0  |

"Direction" is one of the following:

- 0: Message to server.
- 1: Message to client.

All messages are denoted as 4 upper-case hexadecimal digits, like `7DFC`. If this needs to be made explicit, a `0x` prefix will be prepended, like `0x7DFC`.

### Rationales

Just in case someone tries using this on a big endian machine and screws it up, the least significant bits of each byte are opposites.

Framing the whole message instead of just the payload has these advantages:

- We can reuse this for an actual "reliable ordered sequence of datagrams", such as WebSocket.
- Any datagram where the length is too short is handled the same way on top of all transport layers.

------------------------------

# Supervisor bus protocol

## Introduction

Every program that isn't the supervisor itself is spawned from the supervisor, and communicates with the supervisor over the standard I/O file descriptors `stdin` and `stdout`, and logs to `stderr`.

The supervisor is the server, and the other programs running beneath the supervisor are clients.

In this section, `stdin` and `stdout` are relative to the client running on the given supervisor.

## Non-message signalling

- The server can close `stdin` at any point to signal that the client needs to shut down.
- The client can exit with status 0 to signal that it exited happily. There is a chance that this kind of exit is still an error.
- The client can exit with status 1 to signal that it exited with an error.
- The client can exit with status 2 to signal that it wants to be restarted with a clean slate.
- All other exit codes, as well as signal-based aborts, are to be treated as an error.
- The server can close `stdout` before closing `stdin` to signal that it no longer cares about the client, and the server may or may not care if the client is trying to exit.
- If the server closes `stdout`, there are situations where the client MAY ignore any errors when trying to send a message to the server.

## Message list

### Type groups

| Group | Name       |
|------:|------------|
|   `03`| Supervisor |

### Client to server

| Type | Name  |
|-----:|-------|
|`0300`| Ready |

### Server to client

| Type | Name          |
|-----:|---------------|
|`0380`| Welcome       |
|`0382`| Client Upsert |
|`0384`| Client Delete |

## Message descriptions

### `0300` Supervisor Ready

```
  tcp_server_port: u16le,
  type_id: [_]u8,
```

This tells the server that the client is ready to receive instructions and clients.

`tcp_server_port` is the localhost TCP port number to connect to, or 0 if there is no TCP server port to connect to.

`type_id` is a string denoting the type of service this is.

`type_id` MUST be no more than $2^{6}-1 = 63$ **bytes** (not characters or codepoints!).

### `0380` Supervisor Welcome

```
  node_id: u16le,
```

This is your node ID. If it is ever re-sent, it MUST not change, otherwise this is a protocol violation.

`node_id` MUST be at least 1.

### `0382` Supervisor Client Upsert

```
  node_id: u16le,
  tcp_server_port: u16le,
  type_id: [_]u8,
```

A node has been added to the supervisor bus, or has had its details updated.

If you are connected to this `node_id` and the `tcp_server_port` has changed, you MUST connect to the new port and then disconnect from the old port.

### `0384` Supervisor Client Delete

```
  node_id: u16le,
```

A node has been removed from the supervisor bus. If you are connected to this node, and if there is no other reson to hold a connection open, you MUST disconnect.

------------------------------

# Supervisor bus protocol - flows

TODO make this sort of stuff work, modifying it as needed, and ensure the documentation is correct

## General startup flow

### Happy case

1. The server spawns the client.
2. For every client on the bus excluding the current one, the server sends a `0382` Supervisor Client Upsert message to the client.
    - This needs to be done before the "Ready" message is sent, so that the client can connect to other servers.
3. The client initialises.
4. The client sends a `0300` Supervisor Ready message to the server.
5. The server assigns a client ID, and sends a `0380` Supervisor Welcome message to the client to inform it of its node ID.
6. The server broadcasts a `0382` Supervisor Client Upsert message to all clients except for this one with all the details for this client.

The client can attempt to connect to any of these clients at will.

## General shutdown flow

### Server-initiated

1. The server closes the client's `stdin`.
2. The client notices the "end of file" / "end of stream" condition on `stdin`, and shuts down as cleanly as it can.

### Server-initiated, abandoned by server

1. The server closes the client's `stdout` followed by its `stdin`.
2. The client notices the "end of file" / "end of stream" condition on `stdin`, and shuts down as cleanly as it can, even in the face of `stdout` also being closed.

### Client-initiated, happy case

1. The client exits with status 0.

### Client-initiated, error case, after ready

1. The client exits with status 1... or just outright crashes.
2. The server respawns the client as per the "General startup flow" above after an implementation-defined delay (e.g. about 2 seconds).

### Client-initiated, error case, before ready

1. The client exits with status 1... or just outright crashes.
2. The server waits for the client's executable to be updated to a newer version.
3. Assuming that happens, the server then respawns the client as per the "General startup flow" above.

## General update flow

### Happy case

TODO: This needs work, I'm not sure if it will behave how I would want it to behave.

1. The server spawns a new client, which we will call the "new node". The old client is the "old node".
2. The new node initialises.
3. The new node sends a `ready` message to the server.
4. The server tells the old node that the new node wants to take over.
5. The old node connects to the new node.
6. The old node sends a state dump to the new node.
7. The old node now forwards all received messages directly to the new node, while continuing to process them.
    - PROBLEM: Replies may be hard to track. This will need to be one connection per client.
8. The old node tells the server that it is now ready to be transferred.
9. The new node tells the server that it is now ready to be transferred.
10. The server announces to all its clients that connections to the old node are now to go to the new port.
11. The server closes the `stdout` and `stdin` of the old node, and the new node supersedes the old node completely.
12. The old node receives this message, stops processing incoming messages (while still forwarding them to the new node), shuts down everything but the message forwarding, and waits for all its clients to disconnect before its process exits.

### Early failure

1. The server spawns a new client, which we will call the "new node". The old client is the "old node".
2. The new node tries to initialise, but exits or crashes.
3. The server closes the `stdout` and `stdin` of the new node, and continues to use the old node.

### Dump reception failure

1. The server spawns a new client, which we will call the "new node". The old client is the "old node".
2. The new node initialises.
3. The new node sends a `ready` message to the server.
4. The server tells the old node that the new node wants to take over.
5. The old node connects to the new node.
6. The old node sends a state dump to the new node.
7. The old node now forwards all received messages directly to the new node, while continuing to process them.
8. The new node exits with failure or crashes.
9. The server closes the `stdout` and `stdin` of the new node, and continues to use the old node.
10. The old node notices that the port it was trying to forward to has closed. It stops forwarding messages, and continues as usual.

------------------------------

# Renderer protocol

## Introduction

TODO: More introduction stuff.

There are many cool things we can draw a scene onto!

- Computer screens!
- Cellphone screens!
- VR headsets! (Basically, 2 weird screens next to each other! And they move! All the time!)
- Outputs for livestreaming!

To make things even more exciting, if you have a VR headset... if you don't update the video output, people can get sick and/or fall over and injure themselves! Wow! Amazing! Let's not do that!

So, here's the basic idea.

Instead of telling the API to draw certain things at certain points in time before swapping framebuffers around, you tell the API where everything should be, and then you tell it when you've finished updating the scene so it can update everything in one go, so it can make a keyframe.

If you want to show something on a VR headset, you will need a reference point in the scene, and it could draw the scene twice (once for each eye)... and it'll probably be slightly away from the given reference point, maybe by up to about 2 metres.

To keep things somewhat efficient, you only tell the API what needs to be updated. You don't tell it to set everything up every single frame. That's inefficient. It also makes it harder to track changes, just in case we need to move stuff between keyframes.

Got all that? Good, because it's about to get weird.

### Namespaces

Oh, you thought you were the only one talking to a renderer? Hmm. It seems like you'll have to learn to **share**.

Everything else that exists in the renderer belongs to a namespace. So the first thing you'll need to do is say "hello, I'd like to be able to do stuff. Please give me a number." And then the renderer should give you a number. And from there on out, you will be known as that number. It's so beautiful! It's just like prison! Wait, shit-

This exists mostly so that you can have more than 1 session (each in a separate process), and they can all connect to a single renderer.

As an added bonus, you can refer to objects in different namespaces; for example, if you were making a portal to go between two different sessions, and you wanted it to be a seamless transition, that's a sensible way to do it. However, if the namespace gets deleted, then you do need a reasonable fallback.

### Buffers

And this is where it's similar to a low-level graphics API like OpenGL.

A buffer is a place to put any number of binary blobs of arbitrary data. In order to use the data, you have to have a meaning for that data. For example... TODO: work something out and come up with some good names!

### Materials

TODO: Implement me!

We're starting to get to the part where we can actually draw things!

A material has 4 lists for the different stages:

- A list of uniform inputs.
- A list of vertex inputs.
- A list of intermediates, basically "varyings".
- A list of fragment outputs.

These contain a combination of the following:

TODO: Get this right!

| UI  | VI  | In  | FO  | Field             |
|:---:|:---:|:---:|:---:|-------------------|
|  O  |  O  |  O  |  O  | Element type      |
|  O  |  O  |  O  |  O  | Vector length     |
|  O  |  -  |  -  |  -  | Array length      |
|  O  |  O  |  -  |  -  | Offset (in bytes) |
|  O  |  O  |  -  |  -  | Stride (in bytes) |
|  O  |  O  |  O  |  O  | Name              |

The intermediates and the fragment outputs

### Operators

TODO: Implement me!

There are several different types of operators:

- Read from uniform input index N
- Read from input index N
- Do binary operation B from input operators I1 and I2
- Do unary operation U from input operator I
- Do swizzle from input operator I
- Load element N from array in input operator I
- Load element N from structure in input operator I

TODO: Define this properly, and make sure everything has been covered!

TODO: Define how loops work!

WARNING: If a type error and/or cycle occurs, the renderer MUST detect it and refuse to render anything that uses it. The renderer MUST also annoy the hell out of the user in some way, probably with a debug message saying "Fix your shit" or something, and also showing where the error is and/or where the cycle is.

### Slots

TODO: Implement me!

Did you like that low-level graphics API feeling? Cherish that feeling, because we're back to the fancy high-level stuff.

In Resonite, you have objects known as "slots", and every slot that isn't the "root slot" has a parent.

Here, each "slot" has a list of child entries, and each child entry has a child slot, a model matrix, and any extra context that child might need.

By doing it this way, we can refer to the same slot several times.

These are not identical to session slots! These ones only contain enough information to draw something!

WARNING: If there is a cycle in the slot graph, then the results are undefined! There are a few guarantees in this situation:

- The renderer MUST eventually detect the infinite cycle.
- The renderer MUST NOT end up in an infinite loop.
- One the cycle is detected, the renderer MUST stop rendering past the first node that was repeated.
- The renderer MUST annoy the hell out of the user in some way, probably with a debug message saying "Fix your shit" or something, and also showing where the cycle is.

There are algorithms which can accurately detect cycles in graphs, but there exists at least one algorithm which can only detect the infinite loop once it's roughly looped around twice. I'm not sure if I'll use that though. It's probably fine to flag and unflag slots as they are being rendered, and that will detect the cycle as soon as it attempts to loop once.

TODO: Annoy the hell out of the user!

### Cameras

TODO: Implement me!

A camera has a list of composites. We draw the composites in order, starting from the first composite. The depth buffer is not shared between composites. The composites are drawn as if they were alpha-blended full-screen textures.

Each composite has a projection matrix, a model matrix, and a slot reference.

Here's an example of a camera and its composites.

- (Perspective) World, viewed from Player 3's position
- (Perspective) World overlay for Player 3 (e.g. highlighting around items)
- (Orthographic) Heads-up display (HUD) for Player 3

## Message list

### Type groups

| Group | Name       |
|------:|------------|
|   `03`| Namespaces |
|   `05`| Buffers    |

### Client to server

| Type | Name              |
|-----:|-------------------|
|`0300`| Namespace Request |
|`0302`| Namespace Delete  |
|`0500`| Buffer Allocate   |
|`0502`| Buffer Delete     |
|`0504`| Buffer Load       |

### Server to client

| Type | Name                     |
|-----:|--------------------------|
|`0380`| Namespace Request Result |

## Message descriptions

### `0300` Namespace Request

```
  query_cookie: u64le,
  old_namespace_id: u16le,
```

Request a namespace. This SHOULD be the first thing a client sends when it connects, and the client SHOULD wait for a `0380` Namespace Request Result message from the server.

`query_cookie` SHOULD be a sufficiently random 64-bit integer.

`old_namespace_id` is usually 0, unless you have a namespace ID you were using before and you needed to reconnect or something. The server MAY ignore the request and give you a new namespace ID.

If an old renderer is dumping its state into a new renderer process, then the old renderer SHOULD NOT send this message in its main connection.

### `0302` Namespace Delete

```
  namespace_id: u16le,
```

Delete the given namespace. If it doesn't exist, just do nothing.

`namespace_id` MUST be at least 1.

### `0380` Namespace Request Result

```
  query_cookie: u64le,
  namespace_id: u16le,
```

Tells the client what their namespace ID is in response to a `0300` Namespace Request message.

`query_cookie` MUST match what was sent in the request message.

`namespace_id` MUST be at least 1.

### `0500` Buffer Allocate

```
  buffer_id: u16le,
  namespace_id: u16le,
  size_bytes: u32le,
```

Allocates a buffer. Put whatever data you want to in here.

`namespace_id` MUST be at least 1. If it doesn't exist, then this operation is a no-op.

`buffer_id` MUST be at least 1.

If the buffer `namespace_id:buffer_id` exists, reallocate it as if it were a new buffer.

### `0502` Buffer Delete

```
  buffer_id: u16le,
  namespace_id: u16le,
```

Delete the given buffer. If it doesn't exist, just do nothing.

`namespace_id` MUST be at least 1.

`buffer_id` MUST be at least 1.

### `0504` Buffer Load

```
  buffer_id: u16le,
  namespace_id: u16le,
  offset_bytes: u32le,
  data: [_]u8,
```

`namespace_id` MUST be at least 1.

`buffer_id` MUST be at least 1.

If the buffer `namespace_id:buffer_id` doesn't exist, just do nothing.

Otherwise, the data MUST fit within the buffer space - that is:
$$0 \le \texttt{offset\_bytes} \le \left(\texttt{offset\_bytes} + \texttt{data.len}\right) \le \texttt{buffer.size\_bytes}$$

------------------------------

# Session protocol

TODO!

## Introduction

Sessions are where the data is stored and where a bunch of fun things happen.

Unlike ResoniteLink, this interface will be fully documented. It's a binary protocol, so I can't go with JSON and then start pretending that what I have is schemaless, and therefore can somehow be documentationless.

But like ResoniteLink, I will be testing this with a local AI model to make sure it works well with that. This means that there will also be a CLI program for performing read/write operations on a session.

Also, someone really wants this to be AI-native. Personally I don't give a shit about it being specifically "AI-native", but I do like automation, and I do like being able to control a session and read stuff from the session externally. With that in mind, my intent is to make sure it can also be useful for AI.

### Slots

In Resonite, you have objects known as "slots", and every slot that isn't the "root slot" has a parent.

Here, each "slot" has a list of child entries, and each child entry has a child slot and any extra context that child might need.

By doing it this way, we can refer to the same slot several times.
