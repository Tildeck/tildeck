import asyncio
import json
import os
import sys

from websockets.asyncio.client import connect


async def main(server: str, agent_id: str, host: str, port: str) -> None:
    loop = asyncio.get_running_loop()
    ssh_says = asyncio.StreamReader()
    await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(ssh_says), sys.stdin)
    headers = {"Authorization": f"Bearer {os.environ['DEVICE_TOKEN']}", "Tildeck-Protocol": "1"}
    async with connect(
        f"ws://{server}/api/relay/connect", additional_headers=headers, compression=None, proxy=None
    ) as relay:
        await relay.send(json.dumps({"agent_id": agent_id, "host": host, "port": int(port)}))
        answer = json.loads(await relay.recv())
        if answer != {"status": "connected"}:
            sys.exit(f"relay: {answer['error']}")

        async def to_the_machine() -> None:
            while data := await ssh_says.read(32 * 1024):
                await relay.send(data)
            await relay.close()

        sending = asyncio.create_task(to_the_machine())
        async for data in relay:
            if isinstance(data, str):
                sys.exit(f"relay: {json.loads(data)['error']}")
            os.write(sys.stdout.fileno(), data)
        sending.cancel()


asyncio.run(main(*sys.argv[1:]))
